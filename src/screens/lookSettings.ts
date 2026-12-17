// Settings → Look (owner): the lock screen picture and the menu background.
// Choosing a picture shrinks it on this Mac and starts the upload at once (early upload, with a moving bar);
// Save uses the newest picture chosen. Pictures chosen but not saved are deleted again.
import type { Api, LookWhich, Membership, StoreSettings } from '../api'
import { cheatBar, shrinkPicture, tinyPicture } from '../fx'
import { showLocalPicture, showPicture } from '../looks'
import { busy, hideMessage, showMessage } from '../ui'

const LABEL: Record<LookWhich, { title: string; hint: string; remove: string }> = {
  lock: { title: 'Lock screen picture', hint: 'Behind the clock and the code pad.', remove: 'Remove the lock screen picture?' },
  menu: { title: 'Menu background', hint: 'Behind the item buttons on the till, darkened so prices stay easy to read.', remove: 'Remove the menu background?' },
}
const MAX_BYTES = 15 * 1024 * 1024

let leaveHooks: (() => void)[] = []
/** Leaving Settings: pictures uploaded but not saved are deleted. */
export function discardUnsavedLooks(): void {
  const hooks = leaveHooks; leaveHooks = []
  hooks.forEach((h) => h())
}

export function lookSection(el: HTMLElement, api: Api, m: Membership, s: StoreSettings): void {
  discardUnsavedLooks()
  el.innerHTML = `
    <div class="card settings" id="look">
      <h2>Look</h2>
      <p class="hint">Your own pictures (JPEG, PNG, WebP or iPhone photos up to 15 MB). They are made smaller on this Mac before they are sent.</p>
      <div class="look-grid"><div class="look-item" id="look-lock"></div><div class="look-item" id="look-menu"></div></div>
    </div>`
  item('lock', s.lock_bg_path && s.lock_bg_tiny ? { path: s.lock_bg_path, tiny: s.lock_bg_tiny } : null)
  item('menu', s.menu_bg_path && s.menu_bg_tiny ? { path: s.menu_bg_path, tiny: s.menu_bg_tiny } : null)

  function item(which: LookWhich, saved: { path: string; tiny: string } | null) {
    const box = el.querySelector<HTMLElement>(`#look-${which}`)!
    let current = saved
    let pending: { seq: number; tiny: string; path: string | null } | null = null
    let seq = 0, gone = false
    let bar: ReturnType<typeof cheatBar> | null = null
    let freeLocal: (() => void) | null = null
    const forget = (path: string | null) => { if (path) api.removeLookFile(path).catch(() => {}) }
    leaveHooks.push(() => { gone = true; forget(pending?.path ?? null); pending = null; freeLocal?.() })

    function draw() {
      const l = LABEL[which]
      box.innerHTML = `
        <h3>${l.title}</h3>
        <p class="hint">${l.hint}</p>
        <div class="look-preview"></div>
        <div class="look-actions">
          <button type="button" class="secondary" id="look-${which}-choose">Choose picture</button>
          <button type="button" class="primary" id="look-${which}-save" disabled>Save</button>
          <input type="file" id="look-${which}-file" accept="image/jpeg,image/png,image/webp,image/heic,.heic" hidden />
        </div>
        ${current ? `<button type="button" class="link" id="look-${which}-remove">Remove picture</button>` : ''}
        <div class="msg hidden" role="alert"></div>`
      const preview = box.querySelector<HTMLElement>('.look-preview')!
      if (current) showPicture(preview, api, current.path, current.tiny)
      else preview.innerHTML = '<span class="muted">No picture</span>'
      const msg = box.querySelector('.msg')
      const file = box.querySelector<HTMLInputElement>(`#look-${which}-file`)!
      const save = box.querySelector<HTMLButtonElement>(`#look-${which}-save`)!
      box.querySelector(`#look-${which}-choose`)!.addEventListener('click', () => file.click())
      file.addEventListener('change', () => { const f = file.files?.[0]; file.value = ''; if (f) void chosen(f, preview, save, msg) })
      save.addEventListener('click', () => busy(save, msg, async () => {
        if (!pending?.path) return
        await api.setLook(m.store_id, which, pending.path, pending.tiny)
        const old = current?.path ?? null
        current = { path: pending.path, tiny: pending.tiny }; pending = null
        forget(old); freeLocal?.(); freeLocal = null
        draw()
        showMessage(box.querySelector('.msg'), which === 'lock' ? 'Saved. The lock screen shows it now.' : 'Saved. The till shows it now.', 'ok')
      }))
      box.querySelector<HTMLButtonElement>(`#look-${which}-remove`)?.addEventListener('click', (ev) => {
        if (!confirm(LABEL[which].remove)) return
        busy(ev.currentTarget as HTMLButtonElement, msg, async () => {
          await api.setLook(m.store_id, which, null, null)
          forget(current?.path ?? null); current = null
          draw()
          showMessage(box.querySelector('.msg'), 'Removed.', 'ok')
        })
      })
    }

    async function chosen(f: File, preview: HTMLElement, save: HTMLButtonElement, msg: Element | null) {
      const mine = ++seq
      hideMessage(msg)
      if (f.size > MAX_BYTES) return showMessage(msg, 'That picture is over 15 MB — choose a smaller one.')
      let jpeg: Blob, tiny: string
      try { jpeg = await shrinkPicture(f); tiny = await tinyPicture(jpeg) } catch (e) {
        if (mine === seq) showMessage(msg, (e as Error).message)
        return
      }
      if (mine !== seq || gone) return
      // A newer choice replaces the one before it: that one's file is deleted once it is known.
      forget(pending?.path ?? null)
      pending = { seq: mine, tiny, path: null }
      freeLocal?.(); freeLocal = showLocalPicture(preview, jpeg, tiny)
      save.disabled = true
      bar?.fail(); bar = cheatBar(box.querySelector<HTMLElement>('.look-actions')!.parentElement as HTMLElement, 1500)
      box.querySelector('.cheat-bar')?.after(box.querySelector('.msg')!)
      let path: string
      try { path = await api.uploadLook(m.store_id, which, jpeg) } catch (e) {
        if (mine !== seq || gone) return
        bar?.fail(); bar = null; pending = null
        return showMessage(msg, (e as Error).message)
      }
      if (mine !== seq || gone || !pending) { forget(path); return }
      pending.path = path
      bar?.done(); bar = null
      save.disabled = false
      showMessage(msg, 'Ready — press Save to use this picture.', 'ok')
    }

    draw()
  }
}
