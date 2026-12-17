import type { Api, HistoryFilters, HistoryResult, HistoryRow, Membership, Staff, StoreSettings } from '../api'
import { historyCsv, lastDays, whereFilter } from '../history'
import { formatKr } from '../money'
import { busy, esc, hideMessage, mount, showMessage } from '../ui'
import { skeleton, debounce, latestOnly, STALE } from '../fx'
import { receiptHtml } from './receipt'

const today = () => new Intl.DateTimeFormat('sv-SE', { timeZone: 'Europe/Copenhagen' }).format(new Date(Date.now() - 4 * 3600000))
const time = (iso: string | null) =>
  iso ? new Intl.DateTimeFormat('da-DK', { timeStyle: 'short', timeZone: 'Europe/Copenhagen' }).format(new Date(iso)) : ''
const day = (d: string) => new Intl.DateTimeFormat('da-DK', { day: 'numeric', month: 'short', timeZone: 'UTC' }).format(new Date(d + 'T00:00:00Z'))
const pct = (part: number, whole: number) => (whole > 0 ? `${Math.round((part / whole) * 100)} %` : '—')
/** Refunds read "−85,00 kr." with a real minus sign. */
const money = (ore: number) => (ore < 0 ? '−' + formatKr(-ore) : formatKr(ore))

/** Back office → History: every order and refund in a date range, with food cost and profit, a detail view and a download. */
export async function historyScreen(api: Api, m: Membership) {
  const box = mount(skeleton('table'), 'office')
  let staff: Staff[]; let settings: StoreSettings
  try { ;[staff, settings] = await Promise.all([api.listStaff(m.store_id), api.getSettings(m.store_id)]) } catch (e) {
    box.innerHTML = '<div class="card narrow"><div class="msg error"></div></div>'
    return showMessage(box.querySelector('.msg'), (e as Error).message)
  }
  // Only the newest search counts; an error comes back as a value so an old one cannot show up late.
  const searchHistory = latestOnly(() => api.orderHistory(m.store_id, from, to, filters, 0).catch((e: Error) => e))
  const range = lastDays(today(), 7)
  let from = range.from, to = range.to, filters: HistoryFilters = {}
  let result: HistoryResult | null = null, rows: HistoryRow[] = [], page = 0

  function readForm() {
    const v = (id: string) => box.querySelector<HTMLInputElement | HTMLSelectElement>('#' + id)!.value
    from = v('h-from'); to = v('h-to')
    const f: HistoryFilters = {}
    if (v('h-staff')) f.staff_id = v('h-staff')
    if (v('h-method')) f.method = v('h-method') as HistoryFilters['method']
    Object.assign(f, whereFilter(v('h-dine')))
    if (v('h-kind')) f.kind = v('h-kind') as HistoryFilters['kind']
    const no = v('h-order').trim()
    if (no) {
      if (!/^\d{1,6}$/.test(no)) throw new Error('Type an order number, for example 12.')
      f.order_no = Number(no)
    }
    if (!from || !to) throw new Error('Please choose both dates.')
    filters = f
  }

  const sel = (id: string, opts: [string, string][], cur?: string) =>
    `<select id="${id}">${opts.map(([v, l]) => `<option value="${esc(v)}" ${v === (cur ?? '') ? 'selected' : ''}>${esc(l)}</option>`).join('')}</select>`

  function draw() {
    box.innerHTML = `
      <div class="card" id="history">
        <h1>History</h1>
        <p class="hint">Every order and refund, with what the food cost you. Money is without moms except "Total".</p>
        <div class="h-filters">
          <label>From <input type="date" id="h-from" value="${esc(from)}" /></label>
          <label>To <input type="date" id="h-to" value="${esc(to)}" /></label>
          <label>Staff ${sel('h-staff', [['', 'Everyone'], ...staff.map((s) => [s.id, s.display_name] as [string, string])], filters.staff_id)}</label>
          <label>Paid by ${sel('h-method', [['', 'Any payment'], ['cash', 'Cash'], ['card', 'Card'], ['giftcard', 'Gift card'], ['online', 'Online']], filters.method)}</label>
          <label>Where ${sel('h-dine', [['', 'Eat in and takeaway'], ['eat_in', 'Eat in'], ['takeaway', 'Takeaway'], ['online', 'Online orders']], filters.channel === 'online' ? 'online' : filters.dine)}</label>
          <label>Show ${sel('h-kind', [['', 'Sales and refunds'], ['sale', 'Sales'], ['refund', 'Refunds']], filters.kind)}</label>
          <label>Order no. <span class="search-field"><input id="h-order" inputmode="numeric" value="${filters.order_no ?? ''}" placeholder="e.g. 12" autocomplete="off" />
            <span class="search-busy" hidden aria-label="Searching"></span></span></label>
          <div class="h-buttons"><button class="primary" type="button" id="h-show">Show</button>
            <button class="secondary" type="button" id="h-download">Download</button></div>
        </div>
        <div class="msg hidden" role="alert"></div>
        <div id="h-result">${result ? resultHtml(result) : ''}</div>
      </div>`
    const msg = box.querySelector('#history > .msg')
    const show = box.querySelector<HTMLButtonElement>('#h-show')!
    show.addEventListener('click', () => busy(show, msg, async () => {
      readForm(); page = 0
      const res = box.querySelector('#h-result')!, before = res.innerHTML
      res.innerHTML = skeleton('table', 4)  // shapes while the orders come
      const r = await searchHistory()
      if (r === STALE) return
      if (r instanceof Error) { res.innerHTML = before; throw r }
      result = r; rows = r.rows
      draw()
    }))
    const dl = box.querySelector<HTMLButtonElement>('#h-download')!
    dl.addEventListener('click', () => busy(dl, msg, async () => {
      readForm()
      const all = await api.orderHistory(m.store_id, from, to, filters, null)
      const url = URL.createObjectURL(new Blob([historyCsv(all.rows)], { type: 'text/csv;charset=utf-8' }))
      const a = Object.assign(document.createElement('a'), { href: url, download: `history-${from}-${to}.csv` })
      document.body.append(a); a.click(); a.remove()
      setTimeout(() => URL.revokeObjectURL(url), 10000)
    }))
    // The order number searches as you type: a short pause, then only the newest answer is shown.
    const orderBox = box.querySelector<HTMLInputElement>('#h-order')!
    const spinner = box.querySelector<HTMLElement>('.search-busy')!
    const typed = debounce(async () => {
      try { readForm() } catch (e) { spinner.hidden = true; return showMessage(msg, (e as Error).message) }
      hideMessage(msg); page = 0
      const r = await searchHistory()
      if (r === STALE) return
      spinner.hidden = true
      if (r instanceof Error) return showMessage(msg, r.message)
      result = r; rows = r.rows
      drawResult()
    }, 300)
    orderBox.addEventListener('input', () => { spinner.hidden = false; typed() })
    orderBox.addEventListener('keydown', (e) => { if (e.key === 'Enter') show.click() })
    bindResult()
  }

  /** Puts new results on screen without touching the filters (so typing is not interrupted). */
  function drawResult() {
    box.querySelector('#h-result')!.innerHTML = result ? resultHtml(result) : ''
    bindResult()
  }

  function bindResult() {
    const msg = box.querySelector('#history > .msg')
    const more = box.querySelector<HTMLButtonElement>('#h-more')
    more?.addEventListener('click', () => busy(more, msg, async () => {
      const next = await api.orderHistory(m.store_id, from, to, filters, page + 1)
      page += 1; rows = rows.concat(next.rows.filter((r) => !rows.some((x) => x.id === r.id))); result = { ...next, rows }
      drawResult()
    }))
    box.querySelectorAll<HTMLTableRowElement>('#h-rows tr[data-id]').forEach((tr) => tr.addEventListener('click', () => detail(tr.dataset.id!)))
  }

  function resultHtml(r: HistoryResult): string {
    const t = r.totals
    return `
      <div class="fc-totals" id="h-totals">
        <div><span>Orders</span><b>${t.orders}</b></div>
        <div><span>Sales excl. moms</span><b>${money(t.net_ex_vat_ore)}</b></div>
        <div><span>Food cost</span><b>${money(t.cost_ore)}</b></div>
        <div><span>Profit</span><b>${money(t.profit_ore)}</b></div>
        <div><span>Margin</span><b>${pct(t.profit_ore, t.net_ex_vat_ore)}</b></div>
      </div>
      ${t.missing_lines ? `<p class="warn-text" id="h-missing">${t.missing_lines} ${t.missing_lines === 1 ? 'item' : 'items'} sold without a recorded cost</p>` : ''}
      ${r.rows.length ? `<table class="h-table">
        <thead><tr><th>Day</th><th>Time</th><th>Order</th><th>Staff</th><th>Items</th><th class="num">Total</th><th class="num">Food cost</th><th class="num">Profit</th></tr></thead>
        <tbody id="h-rows">${r.rows.map((x) => `
          <tr data-id="${esc(x.id)}" class="${x.kind === 'refund' ? 'refund' : ''}">
            <td>${esc(day(x.business_day))}</td><td>${esc(time(x.finished_at))}</td>
            <td><b>#${x.order_no}</b>${x.kind === 'refund' ? ` <span class="tag refund">refund of #${x.original_order_no ?? '?'}</span>` : ''}</td>
            <td>${esc(x.channel === 'online' ? `Online: ${x.customer_name ?? ''}` : x.staff_name ?? '')}</td><td class="h-sum">${esc(x.summary ?? '')}</td>
            <td class="num">${money(x.total_ore)}</td>
            <td class="num">${money(x.cost_ore)}${x.missing ? ' <span class="warn-text">no cost</span>' : ''}</td>
            <td class="num">${money(x.profit_ore)}</td>
          </tr>`).join('')}</tbody></table>
        ${r.has_more ? '<button class="secondary" type="button" id="h-more">Show more</button>' : ''}`
        : '<p class="muted">No orders match.</p>'}`
  }

  const via = { storeId: m.store_id }  // back office: no till sign-in
  async function detail(id: string) {
    box.innerHTML = skeleton('table')
    try {
      const [sale, costs, refunds] = await Promise.all([api.getSale(id, via), api.orderCosts(m.store_id, id), api.getRefunds({ original: id }, via)])
      const original = sale.refers_to ? await api.getSale(sale.refers_to, via) : null
      const nameOf = (sid: string) => staff.find((s) => s.id === sid)?.display_name ?? ''
      const tops = sale.lines.filter((l) => l.line_type !== 'remove')
      box.innerHTML = `
        <div class="receipt-page h-detail">
          <button class="link no-print" id="h-back">← Back to the list</button>
          <div class="h-detail-cols">
            <div>${receiptHtml(sale, m.store_name, nameOf(sale.staff_id), settings,
              original ? { order_no: original.order_no, business_day: original.business_day } : undefined)}</div>
            <div class="card no-print" id="h-costs">
              <h2>Food cost</h2>
              <table><tbody>${tops.map((l) => {
                const c = costs.get(l.line_no)
                return `<tr><td>${l.parent_line_no ? '&nbsp;&nbsp;' : ''}${l.qty > 1 ? l.qty + '× ' : ''}${esc(l.name)}</td>
                  <td class="num">${c === null || c === undefined ? (['item', 'choice'].includes(l.line_type) ? '<span class="warn-text">no cost</span>' : '—') : money(c)}</td></tr>`
              }).join('')}</tbody></table>
              ${refunds.length ? `<h2>Refunds</h2><ul class="plain">${refunds.map((r) =>
                `<li>${esc(new Intl.DateTimeFormat('da-DK', { dateStyle: 'medium', timeStyle: 'short', timeZone: 'Europe/Copenhagen' }).format(new Date(r.created_at)))}: ${esc(r.reason)}</li>`).join('')}</ul>` : ''}
            </div>
          </div>
          <div class="row no-print" style="margin-top:16px"><button class="secondary" id="h-print">Print copy</button></div>
        </div>`
      box.querySelector('#h-back')!.addEventListener('click', draw)
      box.querySelector('#h-print')!.addEventListener('click', () => window.print())
    } catch (e) {
      box.innerHTML = '<div class="card narrow"><div class="msg error"></div><button class="link" id="h-back">← Back to the list</button></div>'
      showMessage(box.querySelector('.msg'), (e as Error).message)
      box.querySelector('#h-back')!.addEventListener('click', draw)
    }
  }

  draw()
  box.querySelector<HTMLButtonElement>('#h-show')!.click()
}
