import type { Api, Membership, StaffSession } from '../api'
import { mount } from '../ui'
import { can, type PermKey } from '../perms'
import { staffScreen } from './staff'
import { menuScreen } from './menu'
import { cardReaderScreen } from './cardReader'
import { settingsScreen } from './settings'
import { reportsScreen } from './reports'
import { discountsScreen } from './discounts'
import { giftCardsScreen } from './giftcards'
import { ingredientsScreen } from './ingredients'
import { rolesUnsaved } from './roles'
import { historyScreen } from './history'

export type OfficeTab = 'staff' | 'menu' | 'ingredients' | 'discounts' | 'giftcards' | 'card' | 'settings' | 'reports' | 'history'

/** Manager area: opened with a manager/owner code (or first-time setup when there is no staff yet). */
const TABS: { tab: Exclude<OfficeTab, 'settings'>; label: string; perm: PermKey }[] = [
  { tab: 'staff', label: 'Staff', perm: 'bo_staff' },
  { tab: 'menu', label: 'Menu', perm: 'bo_menu' },
  { tab: 'ingredients', label: 'Ingredients', perm: 'bo_ingredients' },
  { tab: 'discounts', label: 'Discounts', perm: 'bo_discounts' },
  { tab: 'giftcards', label: 'Gift cards', perm: 'bo_giftcards' },
  { tab: 'card', label: 'Card reader', perm: 'bo_card' },
  { tab: 'reports', label: 'Reports', perm: 'bo_reports' },
  { tab: 'history', label: 'History', perm: 'bo_history' },
]

/** Back office: each person sees only the tabs their role has ticked (first-time setup, with no staff yet, shows Staff). */
export function backOffice(api: Api, m: Membership, who: StaffSession | null, back: () => void, tab: OfficeTab = 'staff') {
  const isOwner = m.role === 'owner' && (who === null || who.member_role === 'owner')
  const shown = TABS.filter((t) => who === null || can(who.member_perms, t.perm))
  if (tab === 'settings' ? !isOwner : !shown.some((t) => t.tab === tab)) tab = shown[0]?.tab ?? (isOwner ? 'settings' : 'staff')
  const root = mount(`
    <div class="tabs">
      ${shown.map((t) => `<button class="tab ${tab === t.tab ? 'on' : ''}" data-tab="${t.tab}" ${who || t.tab === 'staff' ? '' : 'disabled title="Add your first staff member first"'}>${t.label}</button>`).join('')}
      ${isOwner ? `<button class="tab ${tab === 'settings' ? 'on' : ''}" data-tab="settings">Settings</button>` : ''}
      <span class="grow"></span>
      <button class="link" id="back">Done — close back office</button>
    </div>
    <div id="office"></div>`)
  const mayLeave = () => !rolesUnsaved() || confirm('Leave without saving the role changes?')
  root.querySelectorAll<HTMLButtonElement>('.tab').forEach((b) =>
    b.addEventListener('click', () => { if (mayLeave()) backOffice(api, m, who, back, b.dataset.tab as OfficeTab) }))
  root.querySelector('#back')!.addEventListener('click', () => { if (mayLeave()) back() })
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
