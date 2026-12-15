import type { Api, Membership, StaffSession } from '../api'
import { mount } from '../ui'
import { staffScreen } from './staff'
import { menuScreen } from './menu'
import { cardReaderScreen } from './cardReader'

export type OfficeTab = 'staff' | 'menu' | 'card'

/** Manager area: opened with a manager/owner PIN (or first-time setup when there is no staff yet). */
export function backOffice(api: Api, m: Membership, who: StaffSession | null, back: () => void, tab: OfficeTab = 'staff') {
  const root = mount(`
    <div class="tabs">
      <button class="tab ${tab === 'staff' ? 'on' : ''}" data-tab="staff">Staff</button>
      <button class="tab ${tab === 'menu' ? 'on' : ''}" data-tab="menu" ${who ? '' : 'disabled title="Add your first staff member first"'}>Menu</button>
      <button class="tab ${tab === 'card' ? 'on' : ''}" data-tab="card" ${who ? '' : 'disabled title="Add your first staff member first"'}>Card reader</button>
      <span class="grow"></span>
      <button class="link" id="back">← Back to the PIN screen</button>
    </div>
    <div id="office"></div>`)
  root.querySelectorAll<HTMLButtonElement>('.tab').forEach((b) =>
    b.addEventListener('click', () => backOffice(api, m, who, back, b.dataset.tab as OfficeTab)))
  root.querySelector('#back')!.addEventListener('click', back)
  if (tab === 'menu') menuScreen(api, m)
  else if (tab === 'card') cardReaderScreen(api, m)
  else staffScreen(api, m, who)
}
