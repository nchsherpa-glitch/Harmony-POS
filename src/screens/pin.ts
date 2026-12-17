import type { Api, Membership, StaffSession, StoreSettings } from '../api'
import { hasBackOffice, opensKitchen, showsWelcome } from '../perms'
import { codeResultMessage, isValidCode, isValidPin, pinResultMessage } from '../logic'
import { esc, mount, showMessage, hideMessage } from '../ui'
import { showPicture } from '../looks'
import { skeleton } from '../fx'

export interface PinNav {
  /** Open the back office. `who` is the manager who unlocked it, or null for first-time setup. */
  manageStaff: (who: StaffSession | null) => void
  /** Open the sell screen for the signed-in staff member. */
  sell: (who: StaffSession) => void
  /** Open the kitchen screen (for a device in the kitchen). */
  kitchen: (who: StaffSession) => void
}

const KEYS = ['1', '2', '3', '4', '5', '6', '7', '8', '9', 'clear', '0', 'enter']

/** A number pad. Calls `submit` with what was typed; `auto` sends by itself once that many digits are in. */
function numberPad(root: HTMLElement, max: number, minDots: number, submit: (digits: string) => Promise<void>, auto = 0) {
  let digits = ''
  let sending = false
  const dots = root.querySelector('.dots')!
  const draw = () => {
    dots.innerHTML = Array.from({ length: Math.max(minDots, digits.length) }, (_, i) =>
      `<span class="dot ${i < digits.length ? 'on' : ''}"></span>`).join('')
  }
  const send = async () => {
    sending = true
    const typed = digits
    digits = ''
    try { await submit(typed) } finally { sending = false; draw() }
  }
  const press = (k: string) => {
    if (sending) return
    if (k === 'clear') digits = digits.slice(0, -1)
    else if (k === 'enter') { void send(); return }
    else if (digits.length < max) digits += k
    draw()
    if (auto && digits.length === auto) void send()
  }
  const onKey = (ev: KeyboardEvent) => {
    if (/^[0-9]$/.test(ev.key)) press(ev.key)
    else if (ev.key === 'Backspace') press('clear')
    else if (ev.key === 'Enter') press('enter')
  }
  document.addEventListener('keydown', onKey)
  root.querySelectorAll<HTMLButtonElement>('.pad button').forEach((b) => b.addEventListener('click', () => press(b.dataset.k!)))
  draw()
  return () => document.removeEventListener('keydown', onKey)
}

const padHtml = () => `
  <div class="dots" aria-label="digits entered"></div>
  <div class="pad">
    ${KEYS.map((k) => `<button data-k="${k}" class="${k === 'enter' ? 'enter' : ''}" aria-label="${k}">${
      k === 'clear' ? '⌫' : k === 'enter' ? 'OK' : k}</button>`).join('')}
  </div>
  <div class="msg hidden" role="alert"></div>`

/** First screen: everyone types their own 6-digit code. Cashiers go straight to selling. */
export async function codeScreen(api: Api, m: Membership, nav: PinNav, notice = '') {
  mount(skeleton('lines'))
  let anyStaff: boolean
  let anyManager: boolean
  let withoutCode: { id: string; display_name: string }[]
  let look: StoreSettings | null = null
  try {
    const [staff, todo, settings] = await Promise.all([api.listStaff(m.store_id), api.staffWithoutCode(m.store_id),
      api.getSettings(m.store_id).catch(() => null)])
    look = settings
    anyStaff = staff.some((s) => s.active)
    anyManager = staff.some((s) => s.active && (s.role === 'manager' || s.role === 'owner'))
    withoutCode = todo
  } catch (e) {
    mount('<div class="card narrow"><h1>Problem</h1><div class="msg error"></div></div>')
    showMessage(document.querySelector('.msg'), (e as Error).message)
    return
  }

  const accountCanManage = m.role === 'owner' || m.role === 'manager'
  if (!anyStaff) {
    const root = mount(`
      <div class="card narrow">
        <h1>No staff yet</h1>
        <p class="hint">${accountCanManage
          ? 'Add yourself and your team, each with their own 6-digit code.'
          : 'Ask the owner or a manager to add staff.'}</p>
        ${accountCanManage ? '<button class="primary" id="first">Add your first staff member</button>' : ''}
      </div>`)
    root.querySelector<HTMLButtonElement>('#first')?.addEventListener('click', () => nav.manageStaff(null))
    return
  }

  typeCode()

  function typeCode() {
    const root = mount(`
      <div class="lock">
      <div class="lock-bg" aria-hidden="true"></div>
      <div class="lock-time"><div class="lock-clock" id="lock-clock"></div><div class="lock-date" id="lock-date"></div></div>
      <div class="card narrow lock-card">
        <h1>Type your code</h1>
        <p class="hint">Your personal 6-digit code.</p>
        ${notice ? `<div class="msg error" style="margin:0 0 16px">${esc(notice)}</div>` : ''}
        ${padHtml()}
        ${!anyManager && accountCanManage ? '<button class="link" id="setup" style="width:100%;margin-top:8px">Finish setup: add a manager or owner in the back office</button>' : ''}
        ${withoutCode.length ? '<button class="link" id="firsttime" style="width:100%;margin-top:8px">First time with codes? Use your name and old PIN</button>' : ''}
      </div>
      </div>`)
    showPicture(root.querySelector<HTMLElement>('.lock-bg')!, api, look?.lock_bg_path ?? null, look?.lock_bg_tiny ?? null)
    startClock(root.querySelector<HTMLElement>('#lock-clock')!, root.querySelector<HTMLElement>('#lock-date')!)
    const msg = root.querySelector('.msg[role=alert]')
    const cleanup = numberPad(root, 6, 6, async (code) => {
      if (!isValidCode(code)) { showMessage(msg, 'A code is 6 numbers.'); return }
      hideMessage(msg)
      try {
        const r = await api.startSessionByCode(m.store_id, code)
        if (r.ok) { cleanup(); route(r); return }
        showMessage(msg, codeResultMessage(r.reason))
      } catch (e) {
        showMessage(msg, (e as Error).message)
      }
    }, 6)
    root.querySelector('#firsttime')?.addEventListener('click', () => { cleanup(); pickName() })
    root.querySelector('#setup')?.addEventListener('click', () => { cleanup(); nav.manageStaff(null) })
  }

  function pickName() {
    const root = mount(`
      <div class="card">
        <button class="link" id="back">← Back to the code screen</button>
        <h1>First time with codes</h1>
        <p class="hint">Tap your name, enter your old PIN, then choose your new 6-digit code.</p>
        <div class="names">
          ${withoutCode.map((s) => `<button class="name-btn" data-id="${esc(s.id)}">${esc(s.display_name)}</button>`).join('')}
        </div>
      </div>`)
    root.querySelector('#back')!.addEventListener('click', typeCode)
    root.querySelectorAll<HTMLButtonElement>('.name-btn').forEach((b) =>
      b.addEventListener('click', () => oldPin(withoutCode.find((s) => s.id === b.dataset.id)!)))
  }

  function oldPin(person: { id: string; display_name: string }) {
    const root = mount(`
      <div class="card narrow">
        <button class="link" id="back">← Choose a different name</button>
        <h1>${esc(person.display_name)}</h1>
        <p class="hint">Enter your old PIN.</p>
        ${padHtml()}
      </div>`)
    const msg = root.querySelector('.msg[role=alert]')
    const cleanup = numberPad(root, 6, 4, async (pin) => {
      if (!isValidPin(pin)) { showMessage(msg, 'A PIN is 4 to 6 numbers.'); return }
      hideMessage(msg)
      try {
        const r = await api.startStaffSession(person.id, pin)
        if (r.ok) { cleanup(); chooseCode(r); return }
        showMessage(msg, r.reason === 'use_code' ? codeResultMessage(r.reason) : pinResultMessage(r.reason))
      } catch (e) {
        showMessage(msg, (e as Error).message)
      }
    })
    root.querySelector('#back')!.addEventListener('click', () => { cleanup(); pickName() })
  }

  function chooseCode(r: StaffSession) {
    const root = mount(`
      <form class="card narrow" id="newcode" novalidate>
        <h1>Choose your code</h1>
        <p class="hint">${esc(r.member_name)}, pick 6 numbers that only you know. From now on you sign in with just this code.</p>
        <label for="code1">New code</label>
        <input id="code1" type="password" inputmode="numeric" autocomplete="off" maxlength="6" />
        <label for="code2">Type it again</label>
        <input id="code2" type="password" inputmode="numeric" autocomplete="off" maxlength="6" />
        <button class="primary" type="submit" id="savecode">Save my code</button>
        <div class="msg hidden" role="alert"></div>
      </form>`)
    const form = root.querySelector<HTMLFormElement>('#newcode')!
    const msg = form.querySelector('.msg')
    form.querySelector<HTMLInputElement>('#code1')!.focus()
    form.addEventListener('submit', async (ev) => {
      ev.preventDefault()
      const c1 = form.querySelector<HTMLInputElement>('#code1')!.value.trim()
      const c2 = form.querySelector<HTMLInputElement>('#code2')!.value.trim()
      if (!isValidCode(c1)) return showMessage(msg, 'A code is 6 numbers.')
      if (c1 !== c2) return showMessage(msg, 'The two codes are not the same.')
      const btn = form.querySelector<HTMLButtonElement>('#savecode')!
      btn.disabled = true
      try {
        await api.setOwnCode(r.token!, c1)
        withoutCode = withoutCode.filter((s) => s.id !== r.member_id)
        route(r)
      } catch (e) {
        showMessage(msg, (e as Error).message)
      } finally {
        btn.disabled = false
      }
    })
  }

  /** Cashiers go straight to selling; managers and owners choose. */
  function route(r: StaffSession) {
    if (!showsWelcome(r.member_perms)) { nav.sell(r); return }
    const root = mount(`
      <div class="narrow">
        <div class="welcome">
          <div>Welcome</div>
          <div class="who">${esc(r.member_name)}</div>
          <span class="role-tag">${esc(r.member_role)}</span>
        </div>
        <button class="primary" id="sell">Start selling</button>
        ${opensKitchen(r.member_perms) ? '<button class="secondary" style="width:100%;margin-top:12px" id="kitchen">Kitchen screen</button>' : ''}
        ${hasBackOffice(r.member_perms) ? '<button class="secondary" style="width:100%;margin-top:12px" id="manage">Back office</button>' : ''}
        ${accountCanManage ? '' : '<p class="hint" style="margin-top:8px">This till is signed in with a till account, so staff and menu changes will be refused. Sign in with an owner or manager account to change them.</p>'}
        <button class="secondary" id="done" style="width:100%;margin-top:12px">Done — next person</button>
      </div>`)
    // Show the role's own name (e.g. "Cashier") rather than its level, once it is known.
    Promise.all([api.listStaff(m.store_id), api.listRoles(m.store_id)]).then(([staff, roles]) => {
      const roleId = staff.find((s) => s.id === r.member_id)?.role_id
      const name = roles.find((x) => x.id === roleId)?.name
      const tag = root.querySelector('.role-tag')
      if (name && tag) tag.textContent = name
    }).catch(() => { /* keep the level */ })
    root.querySelector('#manage')?.addEventListener('click', () => nav.manageStaff(r))
    root.querySelector('#sell')!.addEventListener('click', () => nav.sell(r))
    root.querySelector('#kitchen')?.addEventListener('click', () => nav.kitchen(r))
    root.querySelector('#done')!.addEventListener('click', async () => {
      if (r.token) await api.endStaffSession(r.token).catch(() => {})
      typeCode()
    })
  }
}

/** The lock screen's clock and date; stops by itself once the screen is gone. */
function startClock(clock: HTMLElement, date: HTMLElement) {
  const tick = () => {
    if (!clock.isConnected) return clearInterval(t)
    const now = new Date()
    clock.textContent = now.toLocaleTimeString('da-DK', { hour: '2-digit', minute: '2-digit' })
    date.textContent = now.toLocaleDateString('en-GB', { weekday: 'long', day: 'numeric', month: 'long' })
  }
  const t = setInterval(tick, 5000)
  tick()
}
