import type { Api, Membership, Staff, StaffSession } from '../api'
import { canManageStaff, isValidPin, pinResultMessage } from '../logic'
import { esc, mount, showMessage, hideMessage } from '../ui'

export interface PinNav {
  /** Open the back office. `who` is the manager who unlocked it, or null for first-time setup. */
  manageStaff: (who: StaffSession | null) => void
  /** Open the sell screen for the signed-in staff member. */
  sell: (who: StaffSession) => void
  /** Open the kitchen screen (for a device in the kitchen). */
  kitchen: (who: StaffSession) => void
}

export async function pinScreen(api: Api, m: Membership, nav: PinNav, notice = '') {
  mount('<div class="card"><p class="hint">Loading staff…</p></div>')
  let staff: Staff[]
  try {
    staff = (await api.listStaff(m.store_id)).filter((s) => s.active)
  } catch (e) {
    mount('<div class="card narrow"><h1>Problem</h1><div class="msg error"></div></div>')
    showMessage(document.querySelector('.msg'), (e as Error).message)
    return
  }

  const accountCanManage = m.role === 'owner' || m.role === 'manager'
  if (staff.length === 0) {
    const root = mount(`
      <div class="card narrow">
        <h1>No staff yet</h1>
        <p class="hint">${accountCanManage
          ? 'Add yourself and your team, each with their own PIN.'
          : 'Ask the owner or a manager to add staff.'}</p>
        ${accountCanManage ? '<button class="primary" id="first">Add your first staff member</button>' : ''}
      </div>`)
    root.querySelector<HTMLButtonElement>('#first')?.addEventListener('click', () => nav.manageStaff(null))
    return
  }

  pickName()

  function pickName() {
    const root = mount(`
      <div class="card">
        <h1>Who's working?</h1>
        <p class="hint">Tap your name, then enter your PIN.</p>
        ${notice ? `<div class="msg error" style="margin:0 0 16px">${esc(notice)}</div>` : ''}
        <div class="names">
          ${staff.map((s) => `<button class="name-btn" data-id="${esc(s.id)}">${esc(s.display_name)}</button>`).join('')}
        </div>
      </div>`)
    root.querySelectorAll<HTMLButtonElement>('.name-btn').forEach((b) =>
      b.addEventListener('click', () => enterPin(staff.find((s) => s.id === b.dataset.id)!)),
    )
  }

  function enterPin(person: Staff) {
    let pin = ''
    const keys = ['1', '2', '3', '4', '5', '6', '7', '8', '9', 'clear', '0', 'enter']
    const root = mount(`
      <div class="card narrow">
        <button class="link" id="back">← Choose a different name</button>
        <h1>${esc(person.display_name)}</h1>
        <p class="hint">Enter your 4–6 digit PIN.</p>
        <div class="dots" aria-label="PIN digits entered"></div>
        <div class="pad">
          ${keys.map((k) => `<button data-k="${k}" class="${k === 'enter' ? 'enter' : ''}" aria-label="${k}">${
            k === 'clear' ? '⌫' : k === 'enter' ? 'OK' : k}</button>`).join('')}
        </div>
        <div class="msg hidden" role="alert"></div>
      </div>`)
    const msg = root.querySelector('.msg')
    const dots = root.querySelector('.dots')!
    const draw = () => {
      dots.innerHTML = Array.from({ length: Math.max(4, pin.length) }, (_, i) =>
        `<span class="dot ${i < pin.length ? 'on' : ''}"></span>`).join('')
    }
    let sending = false
    const press = async (k: string) => {
      if (sending) return
      if (k === 'clear') pin = pin.slice(0, -1)
      else if (k === 'enter') {
        if (!isValidPin(pin)) { showMessage(msg, 'A PIN is 4 to 6 numbers.'); return }
        sending = true
        hideMessage(msg)
        try {
          const r = await api.startStaffSession(person.id, pin)
          if (r.ok) { cleanup(); welcome(r); return }
          showMessage(msg, pinResultMessage(r.reason))
        } catch (e) {
          showMessage(msg, (e as Error).message)
        } finally {
          sending = false
        }
        pin = ''
      } else if (pin.length < 6) pin += k
      draw()
    }
    const onKey = (ev: KeyboardEvent) => {
      if (/^[0-9]$/.test(ev.key)) press(ev.key)
      else if (ev.key === 'Backspace') press('clear')
      else if (ev.key === 'Enter') press('enter')
    }
    const cleanup = () => document.removeEventListener('keydown', onKey)
    document.addEventListener('keydown', onKey)
    root.querySelectorAll<HTMLButtonElement>('.pad button').forEach((b) =>
      b.addEventListener('click', () => press(b.dataset.k!)))
    root.querySelector('#back')!.addEventListener('click', () => { cleanup(); pickName() })
    draw()
  }

  function welcome(r: StaffSession) {
    const showManage = canManageStaff(r.member_role ?? '')
    const root = mount(`
      <div class="narrow">
        <div class="welcome">
          <div>Welcome</div>
          <div class="who">${esc(r.member_name)}</div>
          <span class="role-tag">${esc(r.member_role)}</span>
        </div>
        <button class="primary" id="sell">Start selling</button>
        <button class="secondary" style="width:100%;margin-top:12px" id="kitchen">Kitchen screen</button>
        ${showManage ? `<button class="secondary" style="width:100%;margin-top:12px" id="manage">Back office (staff &amp; menu)</button>
          ${accountCanManage ? '' : '<p class="hint" style="margin-top:8px">This till is signed in with a till account, so staff and menu changes will be refused. Sign in with an owner or manager account to change them.</p>'}` : ''}
        <button class="link" id="done" style="width:100%;margin-top:8px">Done — next person</button>
      </div>`)
    root.querySelector('#manage')?.addEventListener('click', () => nav.manageStaff(r))
    root.querySelector('#sell')!.addEventListener('click', () => nav.sell(r))
    root.querySelector('#kitchen')!.addEventListener('click', () => nav.kitchen(r))
    root.querySelector('#done')!.addEventListener('click', async () => {
      if (r.token) await api.endStaffSession(r.token).catch(() => {})
      pickName()
    })
  }
}
