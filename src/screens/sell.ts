import { SessionExpired, type Api, type CreatedSale, type Membership, type Menu, type MenuItem, type StaffSession, type StoreSettings } from '../api'
import { basketTotals, describeLine, lineUnitOre, toSalePayload, type BasketChoice, type BasketLine } from '../basket'
import { formatKr, parseKr } from '../money'
import { esc, mount, showMessage } from '../ui'
import { receiptScreen } from './receipt'

export interface SellNav {
  /** Staff ticket expired or staff wants to switch: back to the PIN screen. */
  toPin: (notice?: string) => void
}

type Dine = 'eat_in' | 'takeaway'

export async function sellScreen(api: Api, m: Membership, who: StaffSession, nav: SellNav) {
  const token = who.token!
  let menu: Menu
  let settings: StoreSettings
  let basket: BasketLine[] = []
  let dine: Dine = 'takeaway'
  let currentCat: string | null = null
  let nextKey = 1

  mount('<div class="card"><p class="hint">Loading menu…</p></div>')
  try {
    ;[menu, settings] = await Promise.all([api.getMenu(m.store_id), api.getSettings(m.store_id)])
  } catch (e) {
    mount('<div class="card narrow"><h1>Problem</h1><div class="msg error"></div><button class="link" id="back">← Back</button></div>')
    showMessage(document.querySelector('.msg'), (e as Error).message)
    document.getElementById('back')!.onclick = () => nav.toPin()
    return
  }
  const visibleCats = menu.categories.filter((c) => c.active && menu.items.some((i) => i.category_id === c.id))
  currentCat = visibleCats[0]?.id ?? null

  const groupsFor = (itemId: string) =>
    menu.links.filter((l) => l.item_id === itemId)
      .map((l) => menu.groups.find((g) => g.id === l.group_id && g.active))
      .filter((g): g is NonNullable<typeof g> => !!g)
      .map((g) => ({ group: g, extras: menu.extras.filter((e) => e.group_id === g.id && e.active) }))
      .filter((x) => x.extras.length > 0)

  function handleError(e: unknown, msgEl: Element | null) {
    if (e instanceof SessionExpired) { closeModal(); nav.toPin(e.message); return }
    showMessage(msgEl, (e as Error).message)
  }

  // ---------------- Main screen ----------------
  function draw(notice = '') {
    const items = menu.items.filter((i) => i.category_id === currentCat)
    const totals = basketTotals(basket, menu, settings.tax_rate)
    const root = mount(`
      <div class="sell">
        <section class="sell-menu">
          <div class="sell-top">
            <span class="muted">Selling as <b>${esc(who.member_name)}</b></span>
            <button class="link" id="switch">Switch user</button>
          </div>
          <div class="cat-tabs">
            ${visibleCats.map((c) => `<button class="cat-tab ${c.id === currentCat ? 'on' : ''}" data-cat="${esc(c.id)}">${esc(c.name)}</button>`).join('')}
          </div>
          ${visibleCats.length ? '' : '<p class="hint">The menu is empty. A manager can add items in the Back office → Menu.</p>'}
          <div class="item-grid">
            ${items.map((i) => `<button class="item-btn ${i.active ? '' : 'soldout'}" data-item="${esc(i.id)}" ${i.active ? '' : 'disabled'}>
                <span class="item-name">${esc(i.name)}</span>
                <span class="item-price">${i.active ? formatKr(i.price_ore) : 'Sold out'}</span>
              </button>`).join('')}
          </div>
        </section>
        <aside class="sell-basket card">
          <h2>Order</h2>
          <div class="seg">
            <button class="${dine === 'takeaway' ? 'on' : ''}" data-dine="takeaway">Takeaway</button>
            <button class="${dine === 'eat_in' ? 'on' : ''}" data-dine="eat_in">Eat in</button>
          </div>
          <div class="basket-lines">
            ${basket.length ? basket.map((l) => {
              const d = describeLine(l, menu)
              return `<div class="bline">
                <div class="bline-main">
                  <div><b>${esc(d.title)}</b>${d.details.map((x) => `<div class="muted">${esc(x)}</div>`).join('')}</div>
                  <div class="bline-price">${formatKr(lineUnitOre(l, menu) * l.qty)}</div>
                </div>
                <div class="qty">
                  <button data-dec="${l.key}" aria-label="One less">−</button><span>${l.qty}</span><button data-inc="${l.key}" aria-label="One more">+</button>
                </div>
              </div>`
            }).join('') : '<p class="hint">Tap items to add them.</p>'}
          </div>
          <div class="total-row"><span>Total</span><span id="total">${formatKr(totals.total_ore)}</span></div>
          <div class="muted" style="text-align:right">incl. moms ${formatKr(totals.vat_ore)}</div>
          <div class="msg ${notice ? 'ok' : 'hidden'}">${esc(notice)}</div>
          <button class="primary" id="cash" ${basket.length ? '' : 'disabled'}>Cash</button>
          <button class="secondary" style="width:100%;margin-top:10px" disabled title="Comes in step 5">Card (coming soon)</button>
          ${basket.length ? '<button class="link" id="clear" style="width:100%;margin-top:6px">Clear order</button>' : ''}
        </aside>
      </div>`)

    root.querySelector('#switch')!.addEventListener('click', () => {
      if (basket.length && !confirm('Clear this order and switch user?')) return
      api.endStaffSession(token).catch(() => {})
      nav.toPin()
    })
    root.querySelectorAll<HTMLButtonElement>('[data-cat]').forEach((b) =>
      b.addEventListener('click', () => { currentCat = b.dataset.cat!; draw() }))
    root.querySelectorAll<HTMLButtonElement>('[data-dine]').forEach((b) =>
      b.addEventListener('click', () => { dine = b.dataset.dine as Dine; draw() }))
    root.querySelectorAll<HTMLButtonElement>('[data-item]').forEach((b) =>
      b.addEventListener('click', () => pickItem(menu.items.find((i) => i.id === b.dataset.item)!)))
    root.querySelectorAll<HTMLButtonElement>('[data-inc]').forEach((b) =>
      b.addEventListener('click', () => { const l = basket.find((x) => x.key === b.dataset.inc)!; if (l.qty < 99) l.qty++; draw() }))
    root.querySelectorAll<HTMLButtonElement>('[data-dec]').forEach((b) =>
      b.addEventListener('click', () => {
        const l = basket.find((x) => x.key === b.dataset.dec)!
        l.qty--
        if (l.qty <= 0) basket = basket.filter((x) => x !== l)
        draw()
      }))
    root.querySelector('#clear')?.addEventListener('click', () => { basket = []; draw() })
    root.querySelector('#cash')?.addEventListener('click', cashPayment)
  }

  function add(line: Omit<BasketLine, 'key' | 'qty'>) {
    // Same item with the same choices just bumps the quantity.
    const same = basket.find((b) => JSON.stringify([b.item_id, b.extras, b.choices]) === JSON.stringify([line.item_id, line.extras, line.choices]))
    if (same && same.qty < 99) same.qty++
    else basket.push({ ...line, key: String(nextKey++), qty: 1 })
    closeModal()
    draw()
  }

  // ---------------- Picking an item ----------------
  function pickItem(item: MenuItem) {
    if (item.kind === 'meal') return mealWizard(item)
    const groups = groupsFor(item.id)
    if (!groups.length) return add({ item_id: item.id, extras: [], choices: [] })
    extrasModal(item, (extras) => add({ item_id: item.id, extras, choices: [] }))
  }

  /** Renders tappable extras chips for an item into `el`; returns a getter for the chosen ids. */
  function extrasChips(el: Element, itemId: string, chosen: string[] = []) {
    const picked = new Set(chosen)
    const draw = () => {
      el.innerHTML = groupsFor(itemId).map(({ group, extras }) => `
        <div class="xgroup">
          <div class="muted">${esc(group.name)}${group.max_select ? ` (pick up to ${group.max_select})` : ''}</div>
          <div class="chips">${extras.map((e) => `<button type="button" class="chip ${picked.has(e.id) ? 'on' : ''}" data-x="${esc(e.id)}" data-g="${esc(group.id)}">
            ${esc(e.name)}${e.price_ore ? ` +${formatKr(e.price_ore)}` : ''}</button>`).join('')}</div>
        </div>`).join('')
      el.querySelectorAll<HTMLButtonElement>('[data-x]').forEach((b) => b.addEventListener('click', () => {
        const id = b.dataset.x!
        if (picked.has(id)) picked.delete(id)
        else {
          const g = menu.groups.find((x) => x.id === b.dataset.g)!
          const inGroup = menu.extras.filter((e) => e.group_id === g.id && picked.has(e.id))
          if (g.max_select === 1 && inGroup.length) picked.delete(inGroup[0].id)
          else if (g.max_select && inGroup.length >= g.max_select) return
          picked.add(id)
        }
        draw()
      }))
    }
    draw()
    // Keep the menu's order so identical orders match in the basket.
    return () => menu.extras.filter((e) => picked.has(e.id)).map((e) => e.id)
  }

  function extrasModal(item: MenuItem, done: (extras: string[]) => void) {
    const box = openModal(`
      <h2>${esc(item.name)}</h2>
      <div id="chips"></div>
      <button class="primary" id="ok">Add to order</button>
      <button class="link" id="cancel" style="width:100%">Cancel</button>`)
    const get = extrasChips(box.querySelector('#chips')!, item.id)
    box.querySelector('#ok')!.addEventListener('click', () => done(get()))
    box.querySelector('#cancel')!.addEventListener('click', closeModal)
  }

  function mealWizard(meal: MenuItem) {
    const slots = menu.slots.filter((s) => s.meal_item_id === meal.id).sort((a, b) => a.sort - b.sort)
    const picks: (BasketChoice | null)[] = slots.map(() => null)
    let step = 0
    let getExtras: (() => string[]) | null = null

    const show = () => {
      const slot = slots[step]
      const opts = menu.options.filter((o) => o.slot_id === slot.id).sort((a, b) => a.sort - b.sort)
      const pick = picks[step]
      const box = openModal(`
        <div class="muted">${esc(meal.name)} · step ${step + 1} of ${slots.length}</div>
        <h2>Choose ${esc(slot.name.toLowerCase())}</h2>
        <div class="opt-grid">
          ${opts.map((o) => {
            const it = menu.items.find((i) => i.id === o.item_id)
            if (!it) return ''
            return `<button class="item-btn small ${pick?.item_id === it.id ? 'on' : ''} ${it.active ? '' : 'soldout'}" data-opt="${esc(it.id)}" ${it.active ? '' : 'disabled'}>
              <span class="item-name">${esc(it.name)}</span>
              <span class="item-price">${!it.active ? 'Sold out' : o.price_ore ? '+' + formatKr(o.price_ore) : 'included'}</span></button>`
          }).join('')}
        </div>
        <div id="chips"></div>
        <div class="row" style="margin-top:16px">
          <button class="link" id="back">${step === 0 ? 'Cancel' : '← Back'}</button>
          <button class="primary" id="next" style="margin-top:0" ${pick ? '' : 'disabled'}>${step === slots.length - 1 ? 'Add to order' : 'Next'}</button>
        </div>`)
      getExtras = pick ? extrasChips(box.querySelector('#chips')!, pick.item_id, pick.extras) : null
      box.querySelectorAll<HTMLButtonElement>('[data-opt]').forEach((b) => b.addEventListener('click', () => {
        picks[step] = { slot_id: slot.id, item_id: b.dataset.opt!, extras: picks[step]?.item_id === b.dataset.opt ? picks[step]!.extras : [] }
        show()
      }))
      box.querySelector('#back')!.addEventListener('click', () => {
        if (step === 0) return closeModal()
        if (getExtras && picks[step]) picks[step]!.extras = getExtras()
        step--; show()
      })
      box.querySelector('#next')!.addEventListener('click', () => {
        if (!picks[step]) return
        if (getExtras) picks[step]!.extras = getExtras()
        if (step < slots.length - 1) { step++; show(); return }
        add({ item_id: meal.id, extras: [], choices: picks as BasketChoice[] })
      })
    }
    if (!slots.length) return add({ item_id: meal.id, extras: [], choices: [] })
    show()
  }

  // ---------------- Cash ----------------
  async function cashPayment() {
    const box = openModal('<h2>Cash</h2><p class="hint">Saving the order…</p><div class="msg hidden" role="alert"></div>')
    let sale: CreatedSale
    try {
      sale = await api.createSale(token, dine, toSalePayload(basket))
    } catch (e) {
      handleError(e, box.querySelector('.msg'))
      box.insertAdjacentHTML('beforeend', '<button class="link" id="x" style="width:100%">Close</button>')
      box.querySelector('#x')!.addEventListener('click', closeModal)
      return
    }
    const shown = basketTotals(basket, menu, settings.tax_rate).total_ore
    const total = sale.total_ore
    const quick = [...new Set([total, ...[5000, 10000, 20000, 50000, 100000].filter((v) => v > total)].slice(0, 5))]
    box.innerHTML = `
      <div class="muted">Order #${sale.order_no} · ${dine === 'eat_in' ? 'Eat in' : 'Takeaway'}</div>
      <h2>Cash</h2>
      ${shown !== total ? '<div class="msg error">The menu changed since the order was started; this is the correct total.</div>' : ''}
      <div class="total-row big"><span>To pay</span><span>${formatKr(total)}</span></div>
      <label for="given">Cash given (kr)</label>
      <input id="given" inputmode="decimal" autocomplete="off" placeholder="${(total / 100).toFixed(2).replace('.', ',')}" />
      <div class="chips" style="margin-top:10px">
        ${quick.map((v) => `<button type="button" class="chip" data-q="${v}">${v === total ? 'Exact' : formatKr(v)}</button>`).join('')}
      </div>
      <div class="total-row"><span>Change</span><span id="change">—</span></div>
      <button class="primary" id="pay" disabled>Confirm payment</button>
      <button class="link" id="cancel" style="width:100%">Cancel order payment</button>
      <div class="msg hidden" role="alert"></div>`
    const input = box.querySelector<HTMLInputElement>('#given')!
    const payBtn = box.querySelector<HTMLButtonElement>('#pay')!
    const msg = box.querySelector('.msg.hidden')
    const update = () => {
      const given = parseKr(input.value)
      const ok = given !== null && given >= total
      box.querySelector('#change')!.textContent = given === null ? '—' : ok ? formatKr(given - total) : 'Not enough'
      payBtn.disabled = !ok
    }
    input.addEventListener('input', update)
    input.addEventListener('keydown', (ev) => { if (ev.key === 'Enter' && !payBtn.disabled) payBtn.click() })
    box.querySelectorAll<HTMLButtonElement>('[data-q]').forEach((b) =>
      b.addEventListener('click', () => { input.value = (Number(b.dataset.q) / 100).toFixed(2).replace('.', ','); update() }))
    box.querySelector('#cancel')!.addEventListener('click', async () => {
      // The unpaid order is recorded as cancelled (never deleted), so the basket stays for another try.
      try { await api.cancelSale(token, sale.sale_id) } catch (e) { return handleError(e, msg) }
      closeModal(); draw()
    })
    payBtn.addEventListener('click', async () => {
      const given = parseKr(input.value)
      if (given === null || given < total) { showMessage(msg, 'The cash given is less than the total.'); return }
      payBtn.disabled = true; payBtn.textContent = 'Please wait…'
      try {
        await api.payCash(token, sale.sale_id, given)
      } catch (e) {
        payBtn.disabled = false; payBtn.textContent = 'Confirm payment'
        return handleError(e, msg)
      }
      closeModal()
      basket = []
      dine = 'takeaway'
      currentCat = visibleCats[0]?.id ?? null
      receiptScreen(api, m, sale.sale_id, who.member_name ?? '', settings, () => draw())
    })
    input.focus()
  }

  // ---------------- Modal helpers ----------------
  function openModal(html: string): HTMLElement {
    closeModal()
    document.body.insertAdjacentHTML('beforeend', `<div class="modal-bg" id="modal"><div class="modal card">${html}</div></div>`)
    return document.querySelector<HTMLElement>('#modal .modal')!
  }
  function closeModal() { document.getElementById('modal')?.remove() }

  draw()
}
