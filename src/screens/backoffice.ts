import type { Api, Membership, StaffSession } from '../api'
import { mount } from '../ui'
import { staffScreen } from './staff'
import { menuScreen } from './menu'
import { cardReaderScreen } from './cardReader'
import { settingsScreen } from './settings'
import { reportsScreen } from './reports'
import { discountsScreen } from './discounts'
import { giftCardsScreen } from './giftcards'
import { ingredientsScreen } from './ingredients'
import { historyScreen } from './history'

export type OfficeTab = 'staff' | 'menu' | 'ingredients' | 'discounts' | 'giftcards' | 'card' | 'settings' | 'reports' | 'history'

/** Manager area: opened with a manager/owner code (or first-time setup when there is no staff yet). */
export function backOffice(api: Api, m: Membership, who: StaffSession | null, back: () => void, tab: OfficeTab = 'staff') {
  const root = mount(`
    <div class="tabs">
      <button class="tab ${tab === 'staff' ? 'on' : ''}" data-tab="staff">Staff</button>
      <button class="tab ${tab === 'menu' ? 'on' : ''}" data-tab="menu" ${who ? '' : 'disabled title="Add your first staff member first"'}>Menu</button>
      <button class="tab ${tab === 'ingredients' ? 'on' : ''}" data-tab="ingredients" ${who ? '' : 'disabled title="Add your first staff member first"'}>Ingredients</button>
      <button class="tab ${tab === 'discounts' ? 'on' : ''}" data-tab="discounts" ${who ? '' : 'disabled title="Add your first staff member first"'}>Discounts</button>
      <button class="tab ${tab === 'giftcards' ? 'on' : ''}" data-tab="giftcards" ${who ? '' : 'disabled title="Add your first staff member first"'}>Gift cards</button>
      <button class="tab ${tab === 'card' ? 'on' : ''}" data-tab="card" ${who ? '' : 'disabled title="Add your first staff member first"'}>Card reader</button>
      <button class="tab ${tab === 'reports' ? 'on' : ''}" data-tab="reports" ${who ? '' : 'disabled title="Add your first staff member first"'}>Reports</button>
      <button class="tab ${tab === 'history' ? 'on' : ''}" data-tab="history" ${who ? '' : 'disabled title="Add your first staff member first"'}>History</button>
      ${m.role === 'owner' && (who === null || who.member_role === 'owner') ? `<button class="tab ${tab === 'settings' ? 'on' : ''}" data-tab="settings">Settings</button>` : ''}
      <span class="grow"></span>
      <button class="link" id="back">Done — close back office</button>
    </div>
    <div id="office"></div>`)
  root.querySelectorAll<HTMLButtonElement>('.tab').forEach((b) =>
    b.addEventListener('click', () => backOffice(api, m, who, back, b.dataset.tab as OfficeTab)))
  root.querySelector('#back')!.addEventListener('click', back)
  if (tab === 'menu') menuScreen(api, m)
  else if (tab === 'ingredients') ingredientsScreen(api, m)
  else if (tab === 'discounts') discountsScreen(api, m)
  else if (tab === 'giftcards') giftCardsScreen(api, m)
  else if (tab === 'card') cardReaderScreen(api, m)
  else if (tab === 'reports') reportsScreen(api, m)
  else if (tab === 'history') historyScreen(api, m)
  else if (tab === 'settings') settingsScreen(api, m)
  else staffScreen(api, m, who)
}
