import './style.css'
import { createApi, type Api, type Membership } from './api'
import { esc, mount } from './ui'
import { signInScreen } from './screens/signin'
import { createStoreScreen } from './screens/createStore'
import { codeScreen } from './screens/pin'
import { backOffice } from './screens/backoffice'
import { sellScreen } from './screens/sell'
import { kitchenScreen } from './screens/kitchen'
import { customerScreen } from './screens/customer'
import { watchBusy } from './fx'

watchBusy()

let api: Api
let membership: Membership | null = null

function setBar(html: string) {
  document.getElementById('bar-right')!.innerHTML = html
}

async function signOut() {
  if (!confirm("Sign out this till? You'll need the account password to sign in again.")) return
  if (membership) await api.closeBackOffice(membership.store_id).catch(() => {})
  await api.signOut()
  membership = null
  setBar('')
  signInScreen(api, afterSignIn)
}

export async function afterSignIn() {
  mount('<div class="card narrow"><p class="hint">Loading your store…</p></div>')
  try {
    membership = await api.getMembership()
  } catch (e) {
    mount('<div class="card narrow"><h1>Problem</h1><div class="msg error"></div></div>')
    document.querySelector('.msg')!.textContent = (e as Error).message
    return
  }
  if (!membership) {
    setBar('<button class="ghost" id="signout">Sign out</button>')
    document.getElementById('signout')!.onclick = signOut
    createStoreScreen(api, afterSignIn)
    return
  }
  const email = (await api.currentUserEmail()) ?? ''
  setBar(`<span>${esc(membership.store_name)} · ${esc(email)} (${esc(membership.role)})</span>
          <button class="ghost" id="signout">Sign out</button>`)
  document.getElementById('signout')!.onclick = signOut
  goToPin()
}

export function goToPin(notice = '') {
  if (!membership) return
  const m = membership
  codeScreen(api, m, {
    manageStaff: async (who) => {
      if (who?.token) {
        try { await api.openBackOffice(who.token) } catch (e) { goToPin((e as Error).message); return }
      }
      backOffice(api, m, who, () => { api.closeBackOffice(m.store_id).catch(() => {}); goToPin() })
    },
    sell: (who) => sellScreen(api, m, who, { toPin: goToPin }),
    kitchen: (who) => kitchenScreen(api, m, who, { toPin: goToPin }),
  }, notice)
}

async function start() {
  // The customer screen (opened by the till) needs no sign-in and never talks to the database.
  if (new URLSearchParams(location.search).get('customer') === '1') { customerScreen(); return }
  try {
    api = createApi()
  } catch (e) {
    mount('<div class="card narrow"><h1>Setup needed</h1><div class="msg error"></div></div>')
    document.querySelector('.msg')!.textContent = (e as Error).message
    return
  }
  if (await api.currentUserEmail()) afterSignIn()
  else signInScreen(api, afterSignIn)
}

start()
