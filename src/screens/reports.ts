import type { Api, Membership, Staff, StoreSettings, ZListRow } from '../api'
import { formatKr } from '../money'
import { esc, mount, showMessage } from '../ui'
import { reportHtml, zView } from './zreport'
import { foodCostSection } from './foodcost'

const when = (iso: string) =>
  new Intl.DateTimeFormat('da-DK', { dateStyle: 'short', timeStyle: 'short', timeZone: 'Europe/Copenhagen' }).format(new Date(iso))

/** All Z reports, newest first; open one to see it or print a copy (each copy is logged). */
export async function reportsScreen(api: Api, m: Membership) {
  const box = mount('<div class="card"><p class="hint">Loading reports…</p></div>', 'office')
  let rows: ZListRow[]; let staff: Staff[]; let settings: StoreSettings
  try {
    ;[rows, staff, settings] = await Promise.all([api.listZ(m.store_id), api.listStaff(m.store_id), api.getSettings(m.store_id)])
  } catch (e) {
    box.innerHTML = '<div class="card narrow"><div class="msg error"></div></div>'
    return showMessage(box.querySelector('.msg'), (e as Error).message)
  }
  const nameOf = (id: string) => staff.find((s) => s.id === id)?.display_name ?? '?'

  function list() {
    box.innerHTML = `
      <div class="card" id="food-cost"></div>
      <div class="card">
        <h1>Z reports</h1>
        <p class="hint">A Z report is made with "End of day" on the selling screen. Saved reports can never be changed.</p>
        ${rows.length ? `<div class="z-list">${rows.map((r) => `
          <button class="z-row" data-z="${esc(r.id)}">
            <b>Z${r.z_no}</b><span>${esc(when(r.period_start))} – ${esc(when(r.period_end))}</span>
            <span>net ${formatKr(r.net_ore)}</span>
            <span class="${r.difference_ore ? 'warn-text' : 'muted'}">${r.difference_ore ? `cash ${r.difference_ore < 0 ? 'short' : 'over'} ${formatKr(Math.abs(r.difference_ore))}` : 'cash even'}</span>
          </button>`).join('')}</div>` : '<p class="muted">No Z reports yet.</p>'}
      </div>`
    box.querySelectorAll<HTMLButtonElement>('[data-z]').forEach((b) => b.addEventListener('click', () => open(b.dataset.z!)))
    foodCostSection(api, m, box.querySelector<HTMLElement>('#food-cost')!)
  }

  async function open(id: string) {
    box.innerHTML = '<div class="card"><p class="hint">Loading…</p></div>'
    try {
      const z = await api.getZ(id)
      box.innerHTML = `
        <div class="receipt-page">
          <button class="link no-print" id="back">← All Z reports</button>
          ${reportHtml(zView(z, nameOf, true), m.store_name, settings)}
          <div class="row no-print" style="margin-top:16px"><button class="secondary" id="print">Print copy</button></div>
          <div class="msg hidden no-print" role="alert"></div>
        </div>`
      box.querySelector('#back')!.addEventListener('click', list)
      box.querySelector('#print')!.addEventListener('click', async () => {
        try { await api.zReprinted(id) } catch (e) { return showMessage(box.querySelector('.msg'), (e as Error).message) }
        window.print()
      })
    } catch (e) {
      box.innerHTML = '<div class="card narrow"><div class="msg error"></div><button class="link" id="back">← All Z reports</button></div>'
      showMessage(box.querySelector('.msg'), (e as Error).message)
      box.querySelector('#back')!.addEventListener('click', list)
    }
  }
  list()
}
