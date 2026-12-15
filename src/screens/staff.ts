import type { Api, Membership, StaffSession, Staff } from '../api'
import { isValidCode, staffPayload } from '../logic'
import { busy, esc, mount as mountApp, showMessage } from '../ui'

const mount = (html: string) => mountApp(html, 'office')

export async function staffScreen(api: Api, m: Membership, who: StaffSession | null) {
  // Owner-only parts (add account, owner role) need the owner's code, or a shop with no owner on the staff list yet.
  const isOwnerAccount = () => m.role === 'owner' &&
    (who === null || who.member_role === 'owner' || !staff.some((s) => s.active && s.role === 'owner'))
  let staff: Staff[] = []

  async function load() {
    mount('<div class="card"><p class="hint">Loading staff…</p></div>')
    try {
      staff = await api.listStaff(m.store_id)
    } catch (e) {
      mount('<div class="card narrow"><h1>Problem</h1><div class="msg error"></div></div>')
      showMessage(document.querySelector('.msg'), (e as Error).message)
      return
    }
    list()
  }

  function list(notice = '') {
    const root = mount(`
      <div class="card">
        <div class="top">
          <div>
            <h1>Staff</h1>
            <p class="hint" style="margin:0">${who ? `Unlocked by ${esc(who.member_name)}.` : staff.length ? 'First-time setup. Once a manager or owner is added, their code opens this screen.' : 'Add your first staff member.'}</p>
          </div>
          <button class="secondary" id="add">+ Add staff</button>
        </div>
        ${staff.length ? `
        <table>
          <thead><tr><th>Name</th><th>Role</th><th>Status</th><th></th></tr></thead>
          <tbody>
            ${staff.map((s) => `<tr>
              <td>${esc(s.display_name)}</td>
              <td class="cap">${esc(s.role)}</td>
              <td><span class="badge ${s.active ? 'on' : 'off'}">${s.active ? 'Active' : 'Inactive'}</span></td>
              <td style="text-align:right"><button class="link" data-edit="${esc(s.id)}">Edit</button></td>
            </tr>`).join('')}
          </tbody>
        </table>` : '<p class="hint">No staff yet.</p>'}
        <div class="msg ${notice ? 'ok' : 'hidden'}">${esc(notice)}</div>
      </div>
      ${isOwnerAccount() ? `
      <div class="space"></div>
      <form class="card" id="member">
        <h2>Add an account by email</h2>
        <p class="hint">Gives another login access to this store. First create the login in Supabase → Authentication → Add user.</p>
        <div class="row">
          <div><label for="m-email">Email</label><input id="m-email" type="email" required /></div>
          <div><label for="m-role">Account type</label>
            <select id="m-role"><option value="till">Till (shop computer)</option><option value="manager">Manager</option></select></div>
        </div>
        <button class="primary" type="submit">Add account</button>
        <div class="msg hidden" role="alert"></div>
      </form>` : ''}`)
    root.querySelector('#add')!.addEventListener('click', () => edit(null))
    root.querySelectorAll<HTMLButtonElement>('[data-edit]').forEach((b) =>
      b.addEventListener('click', () => edit(staff.find((s) => s.id === b.dataset.edit)!)))
    const member = root.querySelector<HTMLFormElement>('#member')
    member?.addEventListener('submit', (ev) => {
      ev.preventDefault()
      const email = member.querySelector<HTMLInputElement>('#m-email')!.value
      const role = member.querySelector<HTMLSelectElement>('#m-role')!.value as 'manager' | 'till'
      const msg = member.querySelector('.msg')
      busy(member.querySelector('button')!, msg, async () => {
        await api.addMember(m.store_id, email, role)
        member.reset()
        showMessage(msg, `${email} can now sign in to this store as ${role}.`, 'ok')
      })
    })
  }

  function edit(person: Staff | null) {
    const roles = ['cashier', 'manager', ...(isOwnerAccount() || person?.role === 'owner' ? ['owner'] : [])]
    const root = mount(`
      <form class="card narrow" id="edit" novalidate>
        <h1>${person ? 'Edit ' + esc(person.display_name) : 'Add staff'}</h1>
        <label for="s-name">Name</label>
        <input id="s-name" maxlength="60" required value="${esc(person?.display_name ?? '')}" />
        <label for="s-role">Role</label>
        <select id="s-role">${roles.map((r) =>
          `<option value="${r}" ${person?.role === r ? 'selected' : ''}>${r[0].toUpperCase() + r.slice(1)}</option>`).join('')}</select>
        <label for="s-pin">${person ? 'New code (leave empty to keep the current one)' : 'Code (6 numbers)'}</label>
        <input id="s-pin" inputmode="numeric" autocomplete="off" maxlength="6" ${person ? '' : 'required'} />
        <label class="check"><input type="checkbox" id="s-active" ${person?.active === false ? '' : 'checked'} /> Active (can sign in with their code)</label>
        <button class="primary" type="submit">Save</button>
        <button class="link" type="button" id="cancel">Cancel</button>
        <div class="msg hidden" role="alert"></div>
      </form>`)
    const form = root.querySelector<HTMLFormElement>('#edit')!
    root.querySelector('#cancel')!.addEventListener('click', () => list())
    form.addEventListener('submit', (ev) => {
      ev.preventDefault()
      const f = {
        id: person?.id,
        name: form.querySelector<HTMLInputElement>('#s-name')!.value,
        role: form.querySelector<HTMLSelectElement>('#s-role')!.value,
        pin: form.querySelector<HTMLInputElement>('#s-pin')!.value,
        active: form.querySelector<HTMLInputElement>('#s-active')!.checked,
      }
      busy(form.querySelector('button[type=submit]')!, form.querySelector('.msg'), async () => {
        if (!f.name.trim()) throw new Error('Please type a name.')
        if (!person && !f.pin.trim()) throw new Error('New staff need a code.')
        if (f.pin.trim() && !isValidCode(f.pin.trim())) throw new Error('A code is 6 numbers.')
        await api.saveStaff(staffPayload(m.store_id, f))
        staff = await api.listStaff(m.store_id)
        list(`Saved ${f.name.trim()}.`)
      })
    })
    form.querySelector<HTMLInputElement>('#s-name')!.focus()
  }

  await load()
}
