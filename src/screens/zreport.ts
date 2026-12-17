import { SessionExpired, type Api, type Membership, type PeriodReport, type Role, type Staff, type StaffSession, type StoreSettings, type XReport, type ZReport } from '../api'
import { approvers as approversOf } from '../perms'
import { pinResultMessage } from '../logic'
import { formatKr, parseKr } from '../money'
import { cashDifference, nextOpening, shopLines, validateClose } from '../zreport'
import { esc, mount, showMessage } from '../ui'
import { cheatBar } from '../fx'

const when = (iso: string | null | undefined) =>
  iso ? new Intl.DateTimeFormat('da-DK', { dateStyle: 'short', timeStyle: 'short', timeZone: 'Europe/Copenhagen' }).format(new Date(iso)) : '—'
const line = (label: string, ore: number | string, cls = '') =>
  `<div class="r-line ${cls}"><span>${esc(label)}</span><span>${typeof ore === 'number' ? formatKr(ore) : esc(ore)}</span></div>`
const PRINTED_ITEMS = 10
const minus = (ore: number) => (ore ? -ore : 0)

export interface ReportCash {
  opening_ore: number; expected_ore: number; counted_ore: number; difference_ore: number; reason: string | null
  to_bank_ore: number; next_opening_ore: number; opening_from: string
}
export interface ReportView {
  kind: 'X' | 'Z'; z_no?: number; copy?: boolean; report: PeriodReport; period_start: string | null; period_end: string
  cash?: ReportCash; expected_only?: { opening_ore: number; expected_ore: number } | null
  grand?: { sales_ore: number; refunds_ore: number }; closed_by?: string; approved_by?: string
}

/** The printable X or Z report (80 mm, same look as receipts). */
export function reportHtml(v: ReportView, storeName: string, settings: StoreSettings): string {
  const r = v.report
  const m = r.methods
  const title = v.kind === 'Z' ? `Z-RAPPORT Z${v.z_no}` : 'X-RAPPORT (preview, not a closing)'
  const items = r.items
  const kindLabel = (t: string) => (t === 'choice' ? ' (in meal)' : t === 'extra' ? ' (extra)' : '')
  // Gift cards: kept apart from the food sales above (no moms); shown only when there were any.
  const g = r.gift_cards
  const gin = m.giftcard_in_ore ?? 0, gout = m.giftcard_out_ore ?? 0
  const anyGift = !!g && (g.sold_count + g.refunded_count + g.redeemed_ore + g.returned_ore > 0) || gin + gout > 0
  return `
    <div class="receipt report" id="receipt">
      <div class="r-center"><b class="r-store">${esc(storeName)}</b></div>
      ${shopLines(settings).map((l) => `<div class="r-center">${esc(l)}</div>`).join('')}
      <div class="r-center r-refund">${esc(title)}</div>
      ${v.copy ? '<div class="r-center r-refund">COPY</div>' : ''}
      <div class="r-meta"><span>From ${esc(when(v.period_start))}</span><span>To ${esc(when(v.period_end))}</span></div>
      ${v.closed_by ? `<div class="r-meta"><span>Closed by ${esc(v.closed_by)}</span><span>Approved by ${esc(v.approved_by ?? '')}</span></div>` : ''}
      ${r.first ? `<div class="r-small">Orders ${esc(r.first.business_day)} #${r.first.order_no} – ${esc(r.last!.business_day)} #${r.last!.order_no}</div>` : '<div class="r-small">No orders in this period</div>'}
      <hr />
      ${line(`Sales (${r.sales.count})`, r.sales.total_ore)}
      ${line(`Refunds (${r.refunds.count})`, minus(r.refunds.total_ore))}
      ${line('Net', r.net_ore, 'r-total')}
      ${r.vat.map((x) => `${line(`Moms ${String(x.rate).replace('.', ',')}% (net)`, x.net_vat_ore)}${line('Net excl. moms', x.net_ex_vat_ore)}`).join('')}
      <hr />
      <b>Payments</b>
      ${line('Cash in', m.cash_in_ore)}${line('Cash out (refunds)', minus(m.cash_out_ore))}
      ${line('Card in', m.card_in_ore)}${line('Card out (refunds)', minus(m.card_out_ore))}
      ${anyGift ? `${line('Gift card in', gin)}${line('Gift card out (refunds)', minus(gout))}` : ''}
      ${(m.online_in_ore ?? 0) + (m.online_out_ore ?? 0) > 0 ? `${line('Online in', m.online_in_ore ?? 0)}${line('Online out (refunds)', minus(m.online_out_ore ?? 0))}` : ''}
      ${line('Net cash', m.cash_in_ore - m.cash_out_ore)}${line('Net card', m.card_in_ore - m.card_out_ore)}
      ${anyGift && g ? `<hr /><b>Gift cards (no moms)</b>
        ${line(`Sold (${g.sold_count})`, g.sold_ore)}${line(`Refunded (${g.refunded_count})`, minus(g.refunded_ore))}
        ${line('Paid with gift cards', g.redeemed_ore)}${line('Put back on gift cards', minus(g.returned_ore))}` : ''}
      <hr />
      ${line('Eat in', r.dine.eat_in_ore)}${line('Takeaway', r.dine.takeaway_ore)}
      ${line(`Cancelled orders (${r.cancelled.count})`, r.cancelled.total_ore)}
      ${r.discounts && r.discounts.count ? `<hr />
        ${line(`Discounts (${r.discounts.count})`, minus(r.discounts.amount_ore), 'r-total')}
        ${r.discounts.by_name.map((d) => line(`${d.source === 'voucher' ? 'Voucher: ' : ''}${d.name} (${d.count})`, minus(d.amount_ore))).join('')}
        ${r.discounts.by_staff.map((d) => line(`${d.name}: ${d.count} discount${d.count === 1 ? '' : 's'}`, minus(d.amount_ore))).join('')}
        ${r.discounts.refunded_ore ? line('Of which on refunded items', r.discounts.refunded_ore) : ''}` : ''}
      <hr />
      <b>Staff</b>
      ${r.staff.map((s) => line(`${s.name}: ${s.sales_count} sales${s.refunds_count ? `, ${s.refunds_count} refunds` : ''}`, s.sales_ore - s.refunds_ore)).join('') || '<div class="r-small">—</div>'}
      <hr />
      <b>Items sold</b> <span class="r-small">(menu prices, before discounts)</span>
      ${items.map((i, n) => line(`${i.qty} × ${i.name}${kindLabel(i.line_type)}`, i.amount_ore, n >= PRINTED_ITEMS ? 'no-print' : '')).join('') || '<div class="r-small">—</div>'}
      ${items.length > PRINTED_ITEMS ? `<div class="r-small print-only">… and ${items.length - PRINTED_ITEMS} more (see the screen)</div>` : ''}
      <hr />
      <b>Cash drawer</b>
      ${v.cash ? `
        ${line(`Opening cash (${v.cash.opening_from})`, v.cash.opening_ore)}
        ${line('+ Cash sales', m.cash_in_ore)}${line('− Cash refunds', minus(m.cash_out_ore))}
        ${line('= Expected in drawer', v.cash.expected_ore, 'r-total')}
        ${line('Counted', v.cash.counted_ore)}
        ${line(v.cash.difference_ore < 0 ? 'Difference (short)' : v.cash.difference_ore > 0 ? 'Difference (over)' : 'Difference', v.cash.difference_ore, v.cash.difference_ore ? 'r-warn' : '')}
        ${v.cash.reason ? `<div class="r-small">Reason: ${esc(v.cash.reason)}</div>` : ''}
        ${line('To bank', v.cash.to_bank_ore)}
        ${line('Opening cash for next day', v.cash.next_opening_ore)}`
      : v.expected_only ? `${line('Opening cash', v.expected_only.opening_ore)}${line('+ Cash sales', m.cash_in_ore)}${line('− Cash refunds', minus(m.cash_out_ore))}${line('= Expected in drawer', v.expected_only.expected_ore, 'r-total')}`
      : `${line('Net cash since start', m.cash_in_ore - m.cash_out_ore)}<div class="r-small">Starting cash is entered at the first closing.</div>`}
      ${v.grand ? `<hr /><b>Grand totals since the till started</b>${line('Sales', v.grand.sales_ore)}${line('Refunds', minus(v.grand.refunds_ore))}${line('Net', v.grand.sales_ore - v.grand.refunds_ore)}` : ''}
      <hr />
      <div class="r-center r-small">Printed ${esc(when(new Date().toISOString()))}${v.kind === 'X' ? ' · X reports are not saved' : ''}</div>
    </div>`
}

export function zView(z: ZReport, names: (id: string) => string, copy: boolean): ReportView {
  return {
    kind: 'Z', z_no: z.z_no, copy, report: z.report, period_start: z.period_start, period_end: z.period_end,
    closed_by: names(z.closed_by), approved_by: names(z.approved_by),
    grand: { sales_ore: z.grand_sales_ore, refunds_ore: z.grand_refunds_ore },
    cash: {
      opening_ore: z.opening_ore, expected_ore: z.expected_ore, counted_ore: z.counted_ore, difference_ore: z.difference_ore,
      reason: z.reason, to_bank_ore: z.to_bank_ore, next_opening_ore: z.next_opening_ore,
      opening_from: z.z_no === 1 ? 'starting cash' : `from Z${z.z_no - 1}`,
    },
  }
}

export interface EndOfDayNav { back: () => void; toPin: (notice?: string) => void }

/** End of day at the till: X preview, then Close day (Z) with the cash count and a manager PIN. */
export async function endOfDayScreen(api: Api, m: Membership, who: StaffSession, nav: EndOfDayNav) {
  const token = who.token!
  let staff: Staff[] = []
  let roles: Role[] = []
  let settings: StoreSettings
  let x: XReport

  function problem(e: unknown) {
    if (e instanceof SessionExpired) return nav.toPin(e.message)
    mount('<div class="card narrow"><h1>Problem</h1><div class="msg error"></div><button class="link" id="back">← Back to selling</button></div>')
    showMessage(document.querySelector('.msg'), (e as Error).message)
    document.getElementById('back')!.onclick = nav.back
  }
  const nameOf = (id: string) => staff.find((s) => s.id === id)?.display_name ?? '?'

  async function preview(notice = '') {
    mount('<div class="card"><p class="hint">Adding up…</p></div>')
    try {
      ;[staff, settings, x, roles] = await Promise.all([api.listStaff(m.store_id), api.getSettings(m.store_id), api.xReport(token), api.listRoles(m.store_id)])
    } catch (e) { return problem(e) }
    const first = x.last_z_no === null
    const approvers = approversOf(staff, roles)
    const roleName = (id: string) => roles.find((r) => r.id === id)?.name ?? ''
    const root = mount(`
      <div class="eod">
        <div class="top no-print">
          <h1 style="margin:0">End of day</h1>
          <button class="link" id="back">← Back to selling</button>
        </div>
        <div class="msg ${notice ? 'ok' : 'hidden'} no-print">${esc(notice)}</div>
        <div class="eod-cols">
          <div>
            ${reportHtml({ kind: 'X', report: x.report, period_start: x.period_start, period_end: new Date().toISOString(),
              expected_only: x.opening_ore === null ? null : { opening_ore: x.opening_ore, expected_ore: x.expected_ore! } }, m.store_name, settings)}
            <button class="secondary no-print" id="print" style="margin-top:12px">Print X report</button>
          </div>
          <div class="card no-print close-form">
            <h2 style="margin-top:0">Close day (Z${(x.last_z_no ?? 0) + 1})</h2>
            ${x.pending.length ? `
              <div class="msg error">These orders are still open. Finish or cancel them on the selling screen first:</div>
              <ul class="pending">${x.pending.map((p) => `<li>#${p.order_no} (${esc(p.business_day)}) · ${formatKr(p.total_ore)}${p.card_pending ? ' · waiting for the card reader' : ''}</li>`).join('')}</ul>` : `
              ${first ? `<label for="start">Starting cash (in the drawer when the till started)</label><input id="start" inputmode="decimal" placeholder="e.g. 1500" />` : ''}
              <div class="total-row"><span>Expected in drawer</span><span id="exp">${x.expected_ore === null ? '—' : formatKr(x.expected_ore)}</span></div>
              <label for="counted">Counted cash</label><input id="counted" inputmode="decimal" placeholder="Count the drawer" />
              <div class="total-row"><span>Difference</span><span id="diff">—</span></div>
              <label for="reason">Reason (needed when short or over)</label><input id="reason" maxlength="300" placeholder="e.g. wrong change given" />
              <label for="bank">To bank</label><input id="bank" inputmode="decimal" placeholder="0" />
              <div class="muted">Opening cash for next day: <b id="next">—</b></div>
              <h2>Manager approval</h2>
              ${approvers.length ? `
                <label for="mgr">Manager or owner</label>
                <select id="mgr">${approvers.map((a) => `<option value="${esc(a.id)}" ${a.id === who.member_id ? 'selected' : ''}>${esc(a.display_name)} (${esc(roleName(a.role_id))})</option>`).join('')}</select>
                <label for="mpin">Their code</label>
                <input id="mpin" type="password" inputmode="numeric" autocomplete="off" maxlength="6" />
                <button class="primary" id="close">Close day and print Z</button>` :
                '<p class="msg error">There is no one on the staff list whose role may approve the closing.</p>'}
              <p class="hint">After closing, the Z report can never be changed. New sales go on the next Z.</p>`}
            <div class="msg hidden" role="alert" id="cmsg"></div>
          </div>
        </div>
      </div>`)
    root.querySelector('#back')!.addEventListener('click', nav.back)
    root.querySelector('#print')!.addEventListener('click', () => window.print())
    if (x.pending.length || !approvers.length) return

    const val = (id: string) => root.querySelector<HTMLInputElement>(`#${id}`)?.value ?? ''
    const kr = (id: string, empty: number | null = null) => (val(id).trim() === '' ? empty : parseKr(val(id)))
    const expected = () => {
      if (!first) return x.expected_ore
      const s = kr('start')
      return s === null ? null : s + x.report.methods.cash_in_ore - x.report.methods.cash_out_ore
    }
    const update = () => {
      const e = expected(); const c = kr('counted'); const b = kr('bank', 0)
      root.querySelector('#exp')!.textContent = e === null ? '—' : formatKr(e)
      const d = e !== null && c !== null ? cashDifference(e, c) : null
      const diffEl = root.querySelector('#diff')!
      diffEl.textContent = d ? `${formatKr(d.ore)}${d.kind === 'even' ? '' : ` (${d.kind})`}` : '—'
      diffEl.className = d && d.kind !== 'even' ? 'warn-text' : ''
      root.querySelector('#next')!.textContent = c !== null && b !== null ? formatKr(nextOpening(c, b)) : '—'
    }
    root.querySelectorAll('input').forEach((i) => i.addEventListener('input', update))
    const msg = root.querySelector('#cmsg')
    const btn = root.querySelector<HTMLButtonElement>('#close')!
    btn.addEventListener('click', async () => {
      const bad = (id: string) => val(id).trim() !== '' && parseKr(val(id)) === null
      if (['start', 'counted', 'bank'].some(bad)) return showMessage(msg, 'Type amounts in kroner, for example 1500 or 1500,50.')
      const check = { counted: kr('counted'), bank: kr('bank', 0), reason: val('reason'), expected: expected(), first, starting: first ? kr('start') : null }
      const err = validateClose(check)
      if (err) return showMessage(msg, err)
      const pin = val('mpin')
      if (!/^\d{4,6}$/.test(pin)) return showMessage(msg, 'Ask the manager to type their code.')
      if (!confirm(`Close the day now? Counted ${formatKr(check.counted!)}, to bank ${formatKr(check.bank!)}. This cannot be undone.`)) return
      btn.disabled = true; btn.textContent = 'Closing the day…'
      const bar = cheatBar(btn.parentElement as HTMLElement, 2500)
      try {
        const r = await api.closeDay(token, { counted_ore: check.counted!, to_bank_ore: check.bank!, reason: check.reason,
          manager_id: root.querySelector<HTMLSelectElement>('#mgr')!.value, manager_pin: pin, starting_ore: check.starting })
        if (!r.ok) {
          root.querySelector<HTMLInputElement>('#mpin')!.value = ''
          showMessage(msg, r.reason === 'not_manager' ? 'Only someone whose role may approve can approve the closing.'
            : r.reason === 'locked' ? pinResultMessage('locked') : 'Wrong manager code. Please try again.')
        } else {
          bar.done()
          return showZ(r.z_id, `Day closed: Z${r.z_no} is saved.`)
        }
      } catch (e) {
        bar.fail()
        if (e instanceof SessionExpired) return nav.toPin(e.message)
        showMessage(msg, (e as Error).message)
      }
      bar.fail()
      btn.disabled = false; btn.textContent = 'Close day and print Z'
    })
    update()
  }

  async function showZ(zId: string, notice: string) {
    let z: ZReport
    try { z = await api.getTillZ(token, zId) } catch (e) { return problem(e) }
    const root = mount(`
      <div class="receipt-page">
        <div class="paid-banner no-print"><div>${esc(notice)}</div></div>
        ${reportHtml(zView(z, nameOf, false), m.store_name, settings)}
        <div class="row no-print" style="margin-top:16px">
          <button class="secondary" id="print">Print Z report</button>
          <button class="primary" id="back" style="margin-top:0">Back to selling</button>
        </div>
      </div>`)
    root.querySelector('#print')!.addEventListener('click', () => window.print())
    root.querySelector('#back')!.addEventListener('click', nav.back)
  }

  preview()
}
