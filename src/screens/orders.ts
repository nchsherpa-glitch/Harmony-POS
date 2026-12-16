import { SessionExpired, type Api, type Membership, type OrderRow, type RefundInfo, type Role, type SaleRecord, type Staff, type StaffSession, type StoreSettings } from '../api'
import { approvers as approversOf, can } from '../perms'
import { pinResultMessage } from '../logic'
import { formatKr } from '../money'
import { businessDay, refundBlocked, refundableLines, refundTotal, refundGoesBack, type GiftPaid, type GoesBack } from '../refund'
import { giftCardLabel } from '../giftcard'
import { esc, mount, showMessage } from '../ui'
import { receiptHtml } from './receipt'

export interface OrdersNav {
  /** Back to the sell screen. */
  back: () => void
  toPin: (notice?: string) => void
}

const REASONS = ['Wrong order', 'Customer complaint', 'Mistake at the till', 'Food not as expected']
const time = (iso: string | null) =>
  iso ? new Intl.DateTimeFormat('da-DK', { timeStyle: 'short', timeZone: 'Europe/Copenhagen' }).format(new Date(iso)) : ''

/** Today's (or any day's) orders; open one to see or print its receipt, or to refund it (manager PIN needed). */
export async function ordersScreen(api: Api, m: Membership, who: StaffSession, nav: OrdersNav) {
  const token = who.token!
  const via = { storeId: m.store_id, token }
  let staff: Staff[] = []
  let settings: StoreSettings
  let day = ''
  let search = ''
  // Without the "earlier days" tick, only today's orders (the database checks this too).
  const cashier = !can(who.member_perms, 'orders_past')
  const selfRefund = can(who.member_perms, 'refund_self')
  let roles: Role[] = []

  mount('<div class="card"><p class="hint">Loading orders…</p></div>')
  try {
    ;[staff, settings, roles] = await Promise.all([api.listStaff(m.store_id), api.getSettings(m.store_id), api.listRoles(m.store_id)])
  } catch (e) {
    return problem(e)
  }
  const closeHour = (() => { const [h, mi] = settings.business_day_close.split(':').map(Number); return h + (mi || 0) / 60 })()
  const today = () => businessDay(Date.now(), closeHour)
  day = today()
  const nameOf = (id: string) => staff.find((s) => s.id === id)?.display_name ?? ''

  function problem(e: unknown) {
    if (e instanceof SessionExpired) return nav.toPin(e.message)
    mount('<div class="card narrow"><h1>Problem</h1><div class="msg error"></div><button class="link" id="back">← Back to selling</button></div>')
    showMessage(document.querySelector('.msg'), (e as Error).message)
    document.getElementById('back')!.onclick = nav.back
  }

  // ---------------- List ----------------
  async function list() {
    let rows: OrderRow[]
    try { rows = await api.listOrders(m.store_id, day, token) } catch (e) { return problem(e) }
    const byId = new Map(rows.map((r) => [r.id, r]))
    const shown = rows.filter((r) => !search || String(r.order_no) === search.trim())
    const paid = rows.filter((r) => r.status === 'paid')
    const sum = (kind: 'sale' | 'refund') => paid.filter((r) => r.kind === kind).reduce((a, r) => a + r.total_ore, 0)
    const root = mount(`
      <div class="card">
        <div class="top">
          <h1 style="margin:0">Orders</h1>
          <button class="link" id="back">← Back to selling</button>
        </div>
        <div class="row orders-filter">
          ${cashier ? '<span class="muted" id="today-only">Today</span>'
            : `<label>Day <input type="date" id="day" value="${esc(day)}" max="${esc(today())}" /></label>`}
          <label>Order no. <input id="find" inputmode="numeric" value="${esc(search)}" placeholder="e.g. 12" /></label>
        </div>
        <p class="muted">${paid.filter((r) => r.kind === 'sale').length} paid orders · sales ${formatKr(sum('sale'))}
          · refunds ${formatKr(sum('refund'))}</p>
        <table class="orders">
          <thead><tr><th>#</th><th>Time</th><th></th><th>Paid by</th><th style="text-align:right">Amount</th></tr></thead>
          <tbody>
          ${shown.map((r) => `
            <tr data-id="${esc(r.id)}" class="${r.status !== 'paid' ? 'faded' : ''}">
              <td><b>#${r.order_no}</b></td>
              <td>${time(r.finished_at ?? r.created_at)}</td>
              <td>${r.kind === 'refund' ? `<span class="tag refund">Refund${byId.get(r.refers_to ?? '') ? ` of #${byId.get(r.refers_to!)!.order_no}` : ''}</span>`
                : r.status === 'cancelled' ? '<span class="tag">Cancelled</span>' : r.status === 'pending' ? '<span class="tag">Not paid</span>'
                : r.channel === 'online' ? `<span class="tag online">ONLINE</span> ${esc(r.customer_name ?? '')}`
                : r.dine === 'eat_in' ? 'Eat in' : 'Takeaway'}</td>
              <td>${r.methods.map((x) => (x === 'card' ? 'Card' : x === 'giftcard' ? 'Gift card' : x === 'online' ? 'Online' : 'Cash')).join(' + ')}</td>
              <td style="text-align:right">${r.kind === 'refund' ? '−' : ''}${formatKr(r.total_ore)}</td>
            </tr>`).join('') || `<tr><td colspan="5" class="hint">No orders${search ? ' with that number' : ' on this day'}.</td></tr>`}
          </tbody>
        </table>
      </div>`)
    root.querySelector('#back')!.addEventListener('click', nav.back)
    root.querySelector<HTMLInputElement>('#day')?.addEventListener('change', (ev) => {
      const v = (ev.target as HTMLInputElement).value
      if (v) { day = v; list() }
    })
    const find = root.querySelector<HTMLInputElement>('#find')!
    find.addEventListener('input', () => { search = find.value.replace(/\D/g, ''); list().then(() => {
      const f = document.querySelector<HTMLInputElement>('#find'); if (f) { f.focus(); f.setSelectionRange(f.value.length, f.value.length) } }) })
    root.querySelectorAll<HTMLTableRowElement>('tr[data-id]').forEach((tr) => tr.addEventListener('click', () => detail(tr.dataset.id!)))
  }

  // ---------------- One order ----------------
  async function detail(id: string, notice = '') {
    mount('<div class="card narrow"><p class="hint">Loading…</p></div>')
    let sale: SaleRecord, refunds: RefundInfo[], original: SaleRecord | null = null
    try {
      sale = await api.getSale(id, via)
      if (sale.kind === 'refund') {
        refunds = await api.getRefunds({ refund: id }, via)
        original = sale.refers_to ? await api.getSale(sale.refers_to, via) : null
      } else {
        refunds = await api.getRefunds({ original: id }, via)
      }
    } catch (e) { return problem(e) }
    const items = sale.kind === 'sale' ? refundableLines(sale.lines, refunds) : []
    const blocked = sale.kind === 'sale' && sale.status === 'paid' ? refundBlocked(sale) : null
    const canRefund = !blocked && sale.kind === 'sale' && sale.status === 'paid' && items.some((i) => i.left > 0)
    const info = sale.kind === 'refund' ? refunds[0] : null
    const root = mount(`
      <div class="receipt-page">
        <div class="row no-print" style="justify-content:space-between;margin-bottom:12px">
          <button class="link" id="list">← All orders</button>
        </div>
        ${notice ? `<div class="paid-banner no-print"><div>${esc(notice)}</div></div>` : ''}
        ${info ? `<div class="msg ok no-print">Reason: ${esc(info.reason)} · approved by ${esc(nameOf(info.approved_by))}</div>` : ''}
        ${sale.kind === 'sale' && refunds.length ? `<div class="msg error no-print">Already refunded:
          ${items.filter((i) => i.left < i.sold).map((i) => `${i.sold - i.left} × ${esc(i.title)}`).join(', ')}</div>` : ''}
        ${receiptHtml(sale, m.store_name, nameOf(sale.staff_id), settings,
          original ? { order_no: original.order_no, business_day: original.business_day } : undefined)}
        <div class="row no-print" style="margin-top:16px">
          <button class="secondary" id="print">Print receipt</button>
          ${canRefund ? '<button class="primary" id="refund" style="margin-top:0">Refund…</button>' : ''}
        </div>
        ${blocked ? `<p class="hint no-print" id="refund-blocked">${esc(blocked)}</p>` : ''}
      </div>`)
    root.querySelector('#list')!.addEventListener('click', () => list())
    root.querySelector('#print')!.addEventListener('click', () => window.print())
    root.querySelector('#refund')?.addEventListener('click', () => refundForm(sale, refunds))
  }

  // ---------------- Refund ----------------
  const backLabel = (b: GoesBack) => 'card_id' in b ? `${giftCardLabel(b.last4)} ${formatKr(b.amount_ore)}`
    : `${b.method === 'cash' ? 'Cash' : 'Card'} ${formatKr(b.amount_ore)}`
  async function refundForm(sale: SaleRecord, refunds: RefundInfo[]) {
    // Gift cards that paid for this order, oldest first, with what earlier refunds already put back on each.
    let returned = new Map<string, number>()
    try { returned = await api.giftReturned(sale.id, via) } catch { /* the server still works it out */ }
    const cards: GiftPaid[] = sale.payments.filter((p) => p.method === 'giftcard' && p.external_ref)
      .map((p) => ({ card_id: p.external_ref!, last4: p.last4 ?? '????', paid_ore: p.amount_ore, returned_ore: returned.get(p.external_ref!) ?? 0 }))
    const usedCard = (lineNo: number) => !!sale.sold_cards?.find((c) => c.sold_line_no === lineNo)?.used
    const items = refundableLines(sale.lines, refunds).filter((i) => i.left > 0 && !(i.giftcard && usedCard(i.line_no)))
    const usedLines = refundableLines(sale.lines, refunds).filter((i) => i.left > 0 && i.giftcard && usedCard(i.line_no))
    const pick = new Map<number, number>()
    const paidByCard = sale.payments.some((p) => p.method === 'card')
    let method: 'cash' | 'card' = paidByCard ? 'card' : 'cash'
    const approvers = approversOf(staff, roles)
    const roleName = (id: string) => roles.find((r) => r.id === id)?.name ?? ''
    const root = mount(`
      <div class="card narrow refund-form">
        <button class="link" id="cancel">← Back to order #${sale.order_no}</button>
        <h1>Refund order #${sale.order_no}</h1>
        <p class="hint">Choose what to give back. Extras and meal parts go back with their item.</p>
        <div class="refund-lines">
          ${items.map((i) => `
            <div class="bline">
              <div class="bline-main">
                <div><b>${esc(i.title)}</b> <span class="muted">(${formatKr(i.unit_ore)} each, ${i.left} left${i.discount_ore ? ', less its share of the discount' : ''})</span>
                  ${i.details.map((d) => `<div class="muted">${esc(d)}</div>`).join('')}</div>
              </div>
              <div class="qty"><button data-dec="${i.line_no}" aria-label="One less">−</button><span id="q${i.line_no}">0</span><button data-inc="${i.line_no}" aria-label="One more">+</button></div>
            </div>`).join('')}
          ${usedLines.map((i) => `
            <div class="bline greyed">
              <div class="bline-main"><div><b>${esc(i.title)}</b> <span class="muted">(${formatKr(i.unit_ore)}) — already used, can't be refunded</span></div></div>
            </div>`).join('')}
        </div>
        <button class="link" id="all">Refund everything that is left</button>
        <label>Reason</label>
        <div class="chips">${REASONS.map((r) => `<button type="button" class="chip" data-reason="${esc(r)}">${esc(r)}</button>`).join('')}</div>
        <input id="reason" maxlength="200" placeholder="Or type a reason" style="margin-top:8px" />
        <label>Money back as</label>
        <div class="seg">
          <button type="button" data-method="cash" class="${method === 'cash' ? 'on' : ''}">Cash</button>
          <button type="button" data-method="card" class="${method === 'card' ? 'on' : ''}" ${paidByCard ? '' : 'disabled title="This order was not paid by card"'}>Back to card</button>
        </div>
        <div class="total-row big"><span>To refund</span><span id="rtotal">${formatKr(0)}</span></div>
        <div class="muted" id="rback"></div>
        ${selfRefund ? '<p class="hint">You may give this refund yourself — no manager code needed.</p>' : `<h2>Manager approval</h2>
        ${approvers.length ? `
          <label for="mgr">Manager or owner</label>
          <select id="mgr">${approvers.map((a) => `<option value="${esc(a.id)}" ${a.id === who.member_id ? 'selected' : ''}>${esc(a.display_name)} (${esc(roleName(a.role_id))})</option>`).join('')}</select>
          <label for="mpin">Their code</label>
          <input id="mpin" type="password" inputmode="numeric" autocomplete="off" maxlength="6" />` :
          '<p class="msg error">There is no one on the staff list whose role may approve refunds.</p>'}`}
        <button class="primary" id="go" disabled>Refund</button>
        <div class="msg hidden" role="alert"></div>
      </div>`)
    const msg = root.querySelector('.msg.hidden')
    const go = root.querySelector<HTMLButtonElement>('#go')!
    const reasonEl = root.querySelector<HTMLInputElement>('#reason')!
    const update = () => {
      for (const i of items) root.querySelector(`#q${i.line_no}`)!.textContent = String(pick.get(i.line_no) ?? 0)
      const total = refundTotal(items, pick)
      root.querySelector('#rtotal')!.textContent = formatKr(total)
      // Where the money goes (same rule as the server; its answer is what counts).
      const giftOre = items.filter((i) => i.giftcard).reduce((a, i) => a + i.unit_ore * Math.min(pick.get(i.line_no) ?? 0, i.left), 0)
      root.querySelector('#rback')!.textContent = total && (cards.length || giftOre)
        ? 'Goes back to: ' + refundGoesBack(total, giftOre, cards, method).map(backLabel).join(' · ') : ''
      go.disabled = ![...pick.values()].some((q) => q > 0) || !(selfRefund || approvers.length)
      go.textContent = total ? `Refund ${formatKr(total)}` : 'Refund'
    }
    const bump = (no: number, by: number) => {
      const i = items.find((x) => x.line_no === no)!
      pick.set(no, Math.max(0, Math.min(i.left, (pick.get(no) ?? 0) + by)))
      update()
    }
    root.querySelectorAll<HTMLButtonElement>('[data-inc]').forEach((b) => b.addEventListener('click', () => bump(Number(b.dataset.inc), 1)))
    root.querySelectorAll<HTMLButtonElement>('[data-dec]').forEach((b) => b.addEventListener('click', () => bump(Number(b.dataset.dec), -1)))
    root.querySelector('#all')!.addEventListener('click', () => { for (const i of items) pick.set(i.line_no, i.left); update() })
    root.querySelectorAll<HTMLButtonElement>('[data-reason]').forEach((b) => b.addEventListener('click', () => {
      reasonEl.value = b.dataset.reason!
      root.querySelectorAll('[data-reason]').forEach((x) => x.classList.toggle('on', x === b))
    }))
    root.querySelectorAll<HTMLButtonElement>('[data-method]').forEach((b) => b.addEventListener('click', () => {
      method = b.dataset.method as 'cash' | 'card'
      root.querySelectorAll('[data-method]').forEach((x) => x.classList.toggle('on', x === b))
      update()
    }))
    root.querySelector('#cancel')!.addEventListener('click', () => detail(sale.id))
    go.addEventListener('click', async () => {
      const reason = reasonEl.value.trim()
      const pin = selfRefund ? null : root.querySelector<HTMLInputElement>('#mpin')!.value
      const mgr = selfRefund ? null : root.querySelector<HTMLSelectElement>('#mgr')!.value
      if (reason.length < 3) return showMessage(msg, 'Choose or type a reason for the refund.')
      if (!selfRefund && !/^\d{4,6}$/.test(pin!)) return showMessage(msg, 'Ask the manager to type their code.')
      const lines = items.filter((i) => (pick.get(i.line_no) ?? 0) > 0).map((i) => ({ line_no: i.line_no, qty: pick.get(i.line_no)! }))
      go.disabled = true; const label = go.textContent; go.textContent = 'Please wait…'
      try {
        const r = await api.createRefund(token, sale.id, lines, reason, method, mgr, pin)
        if (!r.ok) {
          root.querySelector<HTMLInputElement>('#mpin')!.value = ''
          showMessage(msg, r.reason === 'not_manager' ? 'Only an active manager or owner can approve refunds.'
            : r.reason === 'locked' ? pinResultMessage('locked') : 'Wrong manager code. Please try again.')
        } else {
          const back = r.back ?? [{ method, amount_ore: r.total_ore }]
          const rest = back.find((b): b is { method: 'cash' | 'card'; amount_ore: number } => 'method' in b)
          const onCards = back.filter((b) => 'card_id' in b).map(backLabel)
          const restText = rest && rest.amount_ore ? (rest.method === 'cash' ? `give back ${formatKr(rest.amount_ore)} in cash` : `sent back to the card: ${formatKr(rest.amount_ore)}`) : ''
          return detail(r.refund_id, `Refund #${r.order_no} done: ${[...onCards.map((t) => `put back on ${t}`), restText].filter(Boolean).join(' · ')}`)
        }
      } catch (e) {
        if (e instanceof SessionExpired) return nav.toPin(e.message)
        showMessage(msg, (e as Error).message)
      }
      go.disabled = false; go.textContent = label
    })
    update()
  }

  list()
}
