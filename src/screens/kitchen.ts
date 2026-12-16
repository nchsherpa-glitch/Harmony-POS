import { ONLINE_OPEN, SessionExpired, type Api, type KitchenStatus, type KitchenTicket, type KitchenToday, type Membership, type Menu, type OnlineAction, type StaffSession } from '../api'
import { amountLabel, clockLabel, dueMs, isTicketLate, kitchenRows, kitchenTally, newArrivals, onlineLine, startsSoon, waitLabel } from '../kitchen'
import { can } from '../perms'
import { esc, mount, showMessage, hideMessage } from '../ui'

export interface KitchenNav {
  toPin: (notice?: string) => void
}

const SHOW_HOURS = 18     // older unfinished tickets are hidden so yesterday's never clutter the screen
const SAFETY_POLL_MS = 20000 // in case a live update is missed (Wi-Fi blip), check anyway every 20 s
const MENU_REFRESH_MS = 5 * 60000 // picks up new ingredients and menu items without leaving the screen
const FOLDED_KEY = 'harmony.kitchen.folded' // menu groups folded shut in the right panel, remembered on this Mac

function readFolded(): Set<string> {
  try {
    const v = JSON.parse(localStorage.getItem(FOLDED_KEY) ?? '[]')
    return new Set(Array.isArray(v) ? v.filter((x): x is string => typeof x === 'string') : [])
  } catch { return new Set() }
}

/** Short "ding" so the kitchen hears a new order. Browsers allow sound because staff tapped their PIN first. */
function ding() {
  try {
    const ctx = new AudioContext()
    const o = ctx.createOscillator(), g = ctx.createGain()
    o.frequency.value = 880
    g.gain.setValueAtTime(0.25, ctx.currentTime)
    g.gain.exponentialRampToValueAtTime(0.001, ctx.currentTime + 0.6)
    o.connect(g).connect(ctx.destination)
    o.start(); o.stop(ctx.currentTime + 0.6)
    o.onended = () => ctx.close()
  } catch { /* no sound available: the card still flashes */ }
}

export function kitchenScreen(api: Api, m: Membership, who: StaffSession, nav: KitchenNav) {
  const token = who.token!
  let tickets: KitchenTicket[] = []
  let menu: Menu | null = null, menuAt = 0
  let today: KitchenToday = { business_day: '', items: [], target_min: 10, used: [], online: { ...ONLINE_OPEN } }
  let ingredients: Record<string, string> = {}
  let seen: Set<string> | null = null
  const fresh = new Set<string>()
  let loading = false, again = false, live = false
  const folded = readFolded()
  const cook = can(who.member_perms, 'kitchen')          // marks orders ready and sets the prep target
  const onlineBoss = can(who.member_perms, 'online')     // opens, delays, pauses or closes online orders
  let onlineBusy = false

  const root = mount(`
    <div class="kitchen">
      <div class="kitchen-top">
        <div><b class="kitchen-title">Kitchen</b> <span class="muted">· ${esc(who.member_name)}</span></div>
        <div class="row" style="gap:12px;align-items:center">
          <button class="k-target" id="target" title="Orders in New turn red after this many minutes">Target 10 min</button>
          <span class="k-target-edit hidden" id="target-edit">
            <label>Turn red after <input id="target-min" type="number" min="1" max="120" step="1" inputmode="numeric"> min</label>
            <button id="target-save">Save</button>
            <button class="link" id="target-cancel">Cancel</button>
          </span>
          <span class="live" id="live">Connecting…</span>
          <button class="link" id="back">← Leave kitchen</button>
        </div>
      </div>
      <div class="online-bar" id="online-bar" aria-live="polite"></div>
      <div class="msg hidden" role="alert" id="kmsg"></div>
      <div class="kitchen-cols">
        <section><h2>New <span class="count" id="n-new">0</span></h2><div class="tickets" id="col-new"></div></section>
        <section><h2>Ready to collect <span class="count" id="n-done">0</span></h2><div class="tickets" id="col-done"></div></section>
        <aside class="tally" aria-label="Today's counts">
          <h2>Sold today</h2><div id="tally"></div>
          <h2 class="used-title">Used today</h2><div id="used"></div>
        </aside>
      </div>
    </div>`)
  const msg = root.querySelector('#kmsg')
  const liveEl = root.querySelector('#live')!

  const stopWatching = api.watchKitchen(m.store_id, load, (on) => { live = on; if (!gone()) draw() })
  const poll = setInterval(load, SAFETY_POLL_MS)
  const clock = setInterval(draw, 15000) // keeps "5 min" waiting times fresh and turns late orders red in time

  function leave(notice?: string) {
    stop()
    nav.toPin(notice)
  }
  function stop() {
    stopWatching()
    clearInterval(poll)
    clearInterval(clock)
  }
  // If something else replaced the screen (for example Sign out), quietly stop.
  // (`root` is the page's outer box, which always stays, so check the kitchen view itself.)
  const view = root.querySelector('.kitchen')!
  const gone = () => { if (!document.body.contains(view)) { stop(); return true } return false }

  root.querySelector('#back')!.addEventListener('click', () => {
    api.endStaffSession(token).catch(() => {})
    leave()
  })

  // Prep target: anyone with the Kitchen tick can change it here.
  const targetBtn = root.querySelector<HTMLButtonElement>('#target')!
  const targetEdit = root.querySelector<HTMLElement>('#target-edit')!
  const targetInput = root.querySelector<HTMLInputElement>('#target-min')!
  const targetSave = root.querySelector<HTMLButtonElement>('#target-save')!
  if (!cook) targetBtn.classList.add('hidden')
  const showEditor = (on: boolean) => { targetEdit.classList.toggle('hidden', !on); targetBtn.classList.toggle('hidden', on) }
  targetBtn.addEventListener('click', () => {
    targetInput.value = String(today.target_min)
    showEditor(true)
    targetInput.focus(); targetInput.select()
  })
  root.querySelector('#target-cancel')!.addEventListener('click', () => { showEditor(false); hideMessage(msg) })
  const saveTarget = async () => {
    targetSave.disabled = true
    try {
      today.target_min = await api.setKitchenTarget(token, Math.round(Number(targetInput.value)))
      hideMessage(msg)
      showEditor(false)
      draw()
    } catch (e) {
      handleError(e)
    } finally {
      targetSave.disabled = false
    }
  }
  targetSave.addEventListener('click', saveTarget)
  targetInput.addEventListener('keydown', (e) => { if (e.key === 'Enter') saveTarget() })

  function handleError(e: unknown) {
    if (e instanceof SessionExpired) { leave(e.message); return }
    showMessage(msg, (e as Error).message)
  }

  async function load() {
    if (gone()) return
    if (loading) { again = true; return }
    loading = true
    try {
      const since = new Date(Date.now() - SHOW_HOURS * 3600000).toISOString()
      const needMenu = !menu || Date.now() - menuAt > MENU_REFRESH_MS
      const [next, counts, fresh_menu] = await Promise.all([
        api.getKitchenTickets(token, since), api.kitchenToday(token), needMenu ? api.getMenu(m.store_id) : Promise.resolve(menu!)])
      if (gone()) return
      today = counts
      if (needMenu) {
        menu = fresh_menu; menuAt = Date.now()
        ingredients = Object.fromEntries(menu.items.filter((i) => i.ingredients).map((i) => [i.id, i.ingredients!]))
      }
      const arrived = newArrivals(seen, next.filter((t) => t.status === 'new').map((t) => t.sale_id))
      seen = new Set(next.map((t) => t.sale_id))
      for (const id of arrived) {
        fresh.add(id)
        setTimeout(() => { fresh.delete(id); if (!gone()) draw() }, 60000)
      }
      if (arrived.length) ding()
      tickets = next
      hideMessage(msg)
      draw()
    } catch (e) {
      handleError(e)
    } finally {
      loading = false
      if (again) { again = false; load() }
    }
  }

  /** The online orders bar: everyone sees the status; the Online orders tick gets the buttons. */
  function onlineHtml(): string {
    const s = today.online
    const btn = (id: string, label: string, cls = '') => `<button class="on-btn ${cls}" id="${id}"${onlineBusy ? ' disabled' : ''}>${label}</button>`
    let buttons = ''
    if (onlineBoss) {
      buttons = s.state === 'open'
        ? `<span class="on-group">${btn('on-delay-15', 'Delay +15')}${btn('on-delay-30', '+30')}${btn('on-delay-45', '+45')}</span>
           <span class="on-group">${btn('on-pause-15', 'Pause 15 min')}${btn('on-pause-30', '30')}${btn('on-pause-60', '60')}</span>
           ${btn('on-close', 'Close for today', 'on-stop')}`
        : btn('on-open', s.state === 'delayed' ? 'Back to normal' : 'Open now', 'on-go')
    }
    return `<span class="on-title">Online orders</span><span class="on-dot ${s.state}" aria-hidden="true">●</span>
      <span class="on-state">${esc(onlineLine(s, Date.now()))}</span><span class="on-buttons">${buttons}</span>`
  }

  async function changeOnline(action: OnlineAction, minutes?: number) {
    if (action === 'close_today' && !confirm('Close online orders until tomorrow?')) return
    onlineBusy = true; draw()
    try {
      today.online = await api.setOnlineStatus(token, action, minutes)
      hideMessage(msg)
    } catch (e) {
      handleError(e)
    } finally {
      onlineBusy = false
      if (!gone()) draw()
    }
  }

  function ticketHtml(t: KitchenTicket): string {
    const now = Date.now()
    const late = t.status === 'new' && isTicketLate(t, now, today.target_min)
    const soon = t.status === 'new' && !late && startsSoon(t, now, today.target_min)
    const rows = kitchenRows(t.lines, ingredients)
    const online = t.channel === 'online' && t.pickup_at
    const dine = online
      ? `<span class="k-online">ONLINE</span><span class="k-name">${esc(t.customer_name ?? '')}</span><span class="k-pickup">for ${clockLabel(Date.parse(t.pickup_at!))}</span>`
      : t.dine === 'eat_in' ? '<span class="dine eat-in">Eat in</span>' : '<span class="dine">Takeaway</span>'
    const starts = soon ? `<div class="k-starts">starts ${clockLabel(Date.parse(t.pickup_at!) - today.target_min * 60000)}</div>` : ''
    const body = rows.map((r) =>
      `<div class="k-row k-${r.kind} kd${Math.min(r.depth, 3)}">${esc(r.text)}</div>`).join('')
    const actions = !cook ? ''
      : t.status === 'new'
      ? `<button class="k-ready" data-act="done" data-id="${esc(t.sale_id)}">Ready ✓</button>`
      : `<button class="k-collected" data-act="collected" data-id="${esc(t.sale_id)}">Collected</button>
         <button class="link k-undo" data-act="new" data-id="${esc(t.sale_id)}">↩ Back to new</button>`
    return `
      <article class="ticket ${t.status} ${fresh.has(t.sale_id) ? 'fresh' : ''} ${late ? 'late' : ''} ${soon ? 'soon' : ''}" data-order="${t.order_no}">
        <header><span class="k-no">#${t.order_no}</span>${dine}${late ? '<span class="k-late">LATE</span>' : ''}<span class="k-wait">${esc(waitLabel(t.paid_at, now))}</span></header>
        ${starts}
        ${t.status === 'new' ? `<div class="k-lines">${body}</div>` : ''}
        ${actions ? `<div class="k-actions">${actions}</div>` : ''}
      </article>`
  }

  /** Right-hand panel: per menu group, how many are waiting to be made and how many were sold today. */
  function tallyHtml(): string {
    if (!menu) return ''
    const groups = kitchenTally(menu, tickets, today.items)
    if (!groups.length) return '<p class="hint">Nothing sold yet today.</p>'
    const row = (cls: string, name: string, make: number, sold: number, attrs = '') =>
      `<div class="tally-row ${cls}"${attrs}><b>${esc(name)}</b><span class="make ${make ? '' : 'zero'}">${make}</span><span>${sold}</span></div>`
    return `<div class="tally-head"><b></b><span>To make</span><span>Sold</span></div>` + groups.map((g) => `
      <div class="tally-group ${folded.has(g.name) ? 'folded' : ''}" data-group="${esc(g.name)}">
        ${row('total', g.name, g.toMake, g.sold, ` role="button" tabindex="0" aria-expanded="${!folded.has(g.name)}" title="Tap to fold or unfold"`)}
        ${g.items.map((i) => row('', i.name, i.toMake, i.sold)).join('')}
      </div>`).join('')
  }

  /** Ingredients used today (from the recipes), in easy units. */
  function usedHtml(): string {
    if (!today.used.length) return '<p class="hint">No ingredients used yet today.</p>'
    return today.used.map((u) =>
      `<div class="used-row"><b>${esc(u.name)}</b><span>${esc(amountLabel(u.qty, u.unit))}</span></div>`).join('')
  }

  function toggleGroup(name: string) {
    if (folded.has(name)) folded.delete(name); else folded.add(name)
    try { localStorage.setItem(FOLDED_KEY, JSON.stringify([...folded])) } catch { /* private mode: only for now */ }
    draw()
  }

  function draw() {
    if (gone()) return
    liveEl.textContent = live ? '● Live' : '● Checking every 20 s'
    liveEl.classList.toggle('on', live)
    const byDue = (a: KitchenTicket, b: KitchenTicket) => dueMs(a, today.target_min) - dueMs(b, today.target_min) || a.order_no - b.order_no
    const newOnes = tickets.filter((t) => t.status === 'new').sort(byDue)
    const ready = tickets.filter((t) => t.status === 'done').sort(byDue)
    const bar = root.querySelector<HTMLElement>('#online-bar')!
    bar.innerHTML = onlineHtml()
    const act = (id: string, a: OnlineAction, mins?: number) => bar.querySelector(id)?.addEventListener('click', () => changeOnline(a, mins))
    for (const n of [15, 30, 45]) act(`#on-delay-${n}`, 'delay', n)
    for (const n of [15, 30, 60]) act(`#on-pause-${n}`, 'pause', n)
    act('#on-close', 'close_today'); act('#on-open', 'open')
    root.querySelector('#n-new')!.textContent = String(newOnes.length)
    root.querySelector('#n-done')!.textContent = String(ready.length)
    root.querySelector('#col-new')!.innerHTML = newOnes.map(ticketHtml).join('') || '<p class="hint">No orders waiting. 🎉</p>'
    root.querySelector('#col-done')!.innerHTML = ready.map(ticketHtml).join('') || '<p class="hint">Nothing waiting to be collected.</p>'
    targetBtn.textContent = `Target ${today.target_min} min`
    root.querySelector('#tally')!.innerHTML = tallyHtml()
    root.querySelector('#used')!.innerHTML = usedHtml()
    root.querySelectorAll<HTMLElement>('.tally-group .tally-row.total').forEach((r) => {
      const name = r.closest<HTMLElement>('.tally-group')!.dataset.group!
      r.addEventListener('click', () => toggleGroup(name))
      r.addEventListener('keydown', (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); toggleGroup(name) } })
    })
    root.querySelectorAll<HTMLButtonElement>('.k-actions button').forEach((b) =>
      b.addEventListener('click', () => setStatus(b, b.dataset.id!, b.dataset.act as KitchenStatus)))
  }

  async function setStatus(btn: HTMLButtonElement, saleId: string, status: KitchenStatus) {
    btn.disabled = true
    // Move it on screen straight away; the server answer (and the live update) confirm it.
    const t = tickets.find((x) => x.sale_id === saleId)
    const before = t?.status
    if (t) {
      if (status === 'collected') tickets = tickets.filter((x) => x !== t)
      else t.status = status
      fresh.delete(saleId)
      draw()
    }
    try {
      await api.setTicketStatus(token, saleId, status)
    } catch (e) {
      if (t && before) { t.status = before; if (!tickets.includes(t)) tickets = [...tickets, t].sort((a, b) => a.paid_at.localeCompare(b.paid_at)); draw() }
      handleError(e)
    }
  }

  load()
}
