import type { Api, CostReport, Membership } from '../api'
import { formatKr } from '../money'
import { busy, esc, showMessage } from '../ui'

const today = () => new Intl.DateTimeFormat('sv-SE', { timeZone: 'Europe/Copenhagen' }).format(new Date())
const pct = (part: number, whole: number) => (whole > 0 ? `${Math.round((part / whole) * 100)} %` : '—')
const day = (d: string) => new Intl.DateTimeFormat('da-DK', { dateStyle: 'medium', timeZone: 'UTC' }).format(new Date(d + 'T00:00:00Z'))

/** Back office → Reports → Food cost: sales excl. moms against what the food cost, for any days you choose. */
export function foodCostSection(api: Api, m: Membership, el: HTMLElement) {
  el.innerHTML = `
    <h1>Food cost</h1>
    <p class="hint">What the food cost you against what you sold, both without moms. Uses the recipes with amounts and the ingredient prices at the time of each sale.</p>
    <div class="row fc-range">
      <div><label for="fc-from">From</label><input type="date" id="fc-from" value="${today()}" /></div>
      <div><label for="fc-to">To</label><input type="date" id="fc-to" value="${today()}" /></div>
      <div><button class="primary" type="button" id="fc-show">Show</button></div>
    </div>
    <div class="msg hidden" role="alert"></div>
    <div id="fc-result"></div>`
  const btn = el.querySelector<HTMLButtonElement>('#fc-show')!
  btn.addEventListener('click', () => busy(btn, el.querySelector('.msg'), async () => {
    const from = el.querySelector<HTMLInputElement>('#fc-from')!.value, to = el.querySelector<HTMLInputElement>('#fc-to')!.value
    if (!from || !to) throw new Error('Please choose both dates.')
    el.querySelector('#fc-result')!.innerHTML = view(await api.costReport(m.store_id, from, to))
  }))
}

function view(r: CostReport): string {
  const items = [...r.items].sort((a, b) => b.cost_ore - a.cost_ore || a.name.localeCompare(b.name, 'da'))
  return `
    <div class="fc-totals" id="fc-totals">
      <div><span>Sales excl. moms</span><b>${formatKr(r.net_ex_vat_ore)}</b></div>
      <div><span>Food cost</span><b>${formatKr(r.cost_ore)}</b></div>
      <div><span>Gross profit</span><b>${formatKr(r.gross_profit_ore)}</b></div>
      <div><span>Margin</span><b>${pct(r.gross_profit_ore, r.net_ex_vat_ore)}</b></div>
    </div>
    ${r.missing_lines ? `<p class="warn-text" id="fc-missing">${r.missing_lines} ${r.missing_lines === 1 ? 'item' : 'items'} sold without a recorded cost</p>
      <p class="hint">These were sold before their recipe had amounts, or typed in by hand. Add amounts on the Menu tab so future sales count.</p>` : ''}
    ${r.days.length ? `<h2>By day</h2>
    <table id="fc-days"><thead><tr><th>Day</th><th>Sales excl. moms</th><th>Food cost</th><th>Gross profit</th><th>Margin</th></tr></thead>
      <tbody>${r.days.map((d) => `<tr><td>${esc(day(d.business_day))}</td><td>${formatKr(d.net_ex_vat_ore)}</td><td>${formatKr(d.cost_ore)}</td>
        <td>${formatKr(d.net_ex_vat_ore - d.cost_ore)}</td><td>${pct(d.net_ex_vat_ore - d.cost_ore, d.net_ex_vat_ore)}</td></tr>`).join('')}</tbody></table>`
      : '<p class="muted">Nothing sold in these days.</p>'}
    ${items.length ? `<h2>By item</h2>
    <table id="fc-items"><thead><tr><th>Item</th><th>Sold</th><th>Food cost</th><th>Each</th></tr></thead>
      <tbody>${items.map((i) => `<tr><td>${esc(i.name)}${i.missing ? ' <span class="warn-text">(some without cost)</span>' : ''}</td><td>${i.qty}</td>
        <td>${formatKr(i.cost_ore)}</td><td>${i.qty ? formatKr(Math.round(i.cost_ore / i.qty)) : '—'}</td></tr>`).join('')}</tbody></table>` : ''}`
}
