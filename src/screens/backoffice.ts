import type { Api, Membership, StaffSession } from '../api'
import { esc, mount } from '../ui'
import { officeNav, type OfficeTab } from '../office'
import { staffScreen } from './staff'
import { menuScreen } from './menu'
import { cardReaderScreen } from './cardReader'
import { settingsScreen } from './settings'
import { reportsScreen } from './reports'
import { discountsScreen } from './discounts'
import { giftCardsScreen } from './giftcards'
import { ingredientsScreen } from './ingredients'
import { rolesSection, rolesUnsaved } from './roles'
import { historyScreen } from './history'
import { discardUnsavedLooks } from './lookSettings'

export type { OfficeTab } from '../office'

/** Back office: a side menu in groups; each person sees only the pages their role has ticked
 *  (first-time setup, with no staff yet, opens only Staff and Roles). */
export function backOffice(api: Api, m: Membership, who: StaffSession | null, back: () => void, tab: OfficeTab = 'staff') {
  const isOwner = m.role === 'owner' && (who === null || who.member_role === 'owner')
  const nav = officeNav(who ? who.member_perms ?? [] : null, isOwner)
  const open = nav.flatMap((g) => g.items).filter((i) => i.enabled)
  if (!open.some((i) => i.tab === tab)) tab = open[0]?.tab ?? 'staff'
  const root = mount(`
    <div class="office">
      <nav class="tabs side" aria-label="Back office">
        <div class="side-shop">${esc(m.store_name)}</div>
        ${nav.map((g) => `
          <div class="side-group">
            <div class="side-title">${g.title}</div>
            ${g.items.map((i) => `<button class="tab ${tab === i.tab ? 'on' : ''}" data-tab="${i.tab}"
              ${i.enabled ? '' : 'disabled title="Add your first staff member first"'}>${i.label}</button>`).join('')}
          </div>`).join('')}
        <button class="link" id="back">← Back to till</button>
      </nav>
      <div id="office" class="office-main"></div>
    </div>`)
  const mayLeave = () => {
    if (rolesUnsaved() && !confirm('Leave without saving the role changes?')) return false
    discardUnsavedLooks()
    return true
  }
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
  else if (tab === 'roles') {
    void rolesSection(mount('', 'office'), api, m, () => {})
  } else staffScreen(api, m, who)
}
