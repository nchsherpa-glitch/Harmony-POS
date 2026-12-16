import type { Api, Membership, Role } from '../api'
import { PERMS } from '../perms'
import { esc, showMessage } from '../ui'

interface Draft { id: string; saved: boolean; name: string; kind: Role['kind']; perms: Set<string>; changed: boolean }

/** The owner's Roles grid: what each role may do, down the side; one column per role. Changes are kept until Save. */
let unsaved = false
/** True while the Roles grid on screen has ticks or names that were not saved yet. */
export function rolesUnsaved(): boolean {
  return unsaved && document.getElementById('roles') !== null
}

export async function rolesSection(el: HTMLElement, api: Api, m: Membership, onChange: () => void): Promise<void> {
  let drafts: Draft[]
  let newNo = 0
  const fromRole = (r: Role): Draft => ({ id: r.id, saved: true, name: r.name, kind: r.kind, perms: new Set(r.perms), changed: false })
  try {
    drafts = (await api.listRoles(m.store_id)).map(fromRole)
  } catch (e) {
    el.innerHTML = '<div class="card" id="roles"><h2>Roles</h2><div class="msg error"></div></div>'
    showMessage(el.querySelector('.msg'), (e as Error).message)
    return
  }

  const nextName = () => {
    const taken = new Set(drafts.map((d) => d.name.trim().toLowerCase()))
    for (let i = 1; ; i++) { const n = i === 1 ? 'New role' : `New role ${i}`; if (!taken.has(n.toLowerCase())) return n }
  }

  function draw(notice = '', error = '') {
    unsaved = drafts.some((d) => d.changed)
    const head = (d: Draft) => d.kind === 'owner'
      ? `<th data-role="${esc(d.id)}"><span class="r-owner">${esc(d.name)}</span></th>`
      : `<th data-role="${esc(d.id)}"><input class="r-name" maxlength="30" value="${esc(d.name)}" aria-label="Role name" />
           <button type="button" class="link r-del" title="Delete this role">Delete</button></th>`
    const cell = (d: Draft, key: string) => `<td><label class="r-tick"><input type="checkbox" class="r-perm" data-role="${esc(d.id)}" data-perm="${key}"
        ${d.kind === 'owner' || d.perms.has(key) ? 'checked' : ''} ${d.kind === 'owner' ? 'disabled' : ''} /></label></td>`
    const group = (g: 'till' | 'backoffice', title: string) =>
      `<tr class="r-group"><td colspan="${drafts.length + 1}">${title}</td></tr>` +
      PERMS.filter((p) => p.group === g).map((p) =>
        `<tr data-perm="${p.key}"><td class="r-label">${esc(p.label)}</td>${drafts.map((d) => cell(d, p.key)).join('')}</tr>`).join('')
    el.innerHTML = `
      <div class="card" id="roles">
        <h2>Roles</h2>
        <p class="hint">Tick what each role may do. The Owner can always do everything. Selling, taking payment and closing the day are open to every role.</p>
        <div class="roles-scroll">
          <table class="roles-grid">
            <thead><tr><th></th>${drafts.map(head).join('')}</tr></thead>
            <tbody>${group('till', 'On the till')}${group('backoffice', 'Back office')}</tbody>
          </table>
        </div>
        <div class="roles-actions">
          <button type="button" class="secondary" id="add-role">+ New role</button>
          <button type="button" class="primary" id="roles-save">Save roles</button>
        </div>
        <div class="msg ${notice ? 'ok' : error ? 'error' : 'hidden'}" role="alert">${esc(notice || error)}</div>
      </div>`
    const msg = el.querySelector('#roles .msg')
    const find = (id: string) => drafts.find((d) => d.id === id)!

    el.querySelectorAll<HTMLInputElement>('.r-perm').forEach((b) => b.addEventListener('change', () => {
      const d = find(b.dataset.role!)
      if (b.checked) d.perms.add(b.dataset.perm!); else d.perms.delete(b.dataset.perm!)
      d.changed = true; unsaved = true
    }))
    el.querySelectorAll<HTMLInputElement>('.r-name').forEach((i) => i.addEventListener('input', () => {
      const d = find(i.closest<HTMLElement>('th')!.dataset.role!)
      d.name = i.value; d.changed = true; unsaved = true
    }))
    el.querySelectorAll<HTMLButtonElement>('.r-del').forEach((b) => b.addEventListener('click', async () => {
      const d = find(b.closest<HTMLElement>('th')!.dataset.role!)
      if (!d.saved) { drafts = drafts.filter((x) => x !== d); return draw() }
      if (!confirm(`Delete the role ${d.name}?`)) return
      b.disabled = true
      try {
        await api.deleteRole(m.store_id, d.id)
        drafts = drafts.filter((x) => x !== d)
        onChange()
        draw(`Deleted ${d.name}.`)
      } catch (e) {
        b.disabled = false
        showMessage(msg, `${(e as Error).message}. Give those people another role first.`)
      }
    }))
    el.querySelector('#add-role')!.addEventListener('click', () => {
      const cashier = drafts.find((d) => d.saved && d.name.toLowerCase() === 'cashier')
      drafts.push({ id: `new${++newNo}`, saved: false, name: nextName(), kind: 'custom',
        perms: new Set(cashier ? cashier.perms : ['orders_today']), changed: true })
      draw()
    })
    el.querySelector<HTMLButtonElement>('#roles-save')!.addEventListener('click', async (ev) => {
      const btn = ev.currentTarget as HTMLButtonElement
      btn.disabled = true
      try {
        for (const d of drafts.filter((x) => x.changed && x.kind !== 'owner')) {
          const id = await api.saveRole(m.store_id, { id: d.saved ? d.id : null, name: d.name,
            perms: PERMS.map((p) => p.key).filter((k) => d.perms.has(k)) })
          Object.assign(d, { id, saved: true, name: d.name.trim(), changed: false })
        }
        onChange()
        draw('Saved roles.')
      } catch (e) {
        btn.disabled = false
        draw('', (e as Error).message)
      }
    })
  }
  draw()
}
