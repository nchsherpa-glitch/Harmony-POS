// Small helpers for building screens.
export function esc(s: unknown): string {
  return String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!)
}

export function mount(html: string, target = 'app'): HTMLElement {
  const app = document.getElementById(target) ?? document.getElementById('app')!
  app.innerHTML = html
  // Each new screen fades in (switched off by the stylesheet when the Mac asks for less motion).
  app.classList.remove('fade-in'); void app.offsetWidth; app.classList.add('fade-in')
  return app
}

export function showMessage(el: Element | null, text: string, kind: 'error' | 'ok' = 'error') {
  if (!el) return
  el.className = `msg ${kind}`
  el.textContent = text
}

export function hideMessage(el: Element | null) {
  if (el) el.className = 'msg hidden'
}

/** Runs an action while the button shows "Please wait…" and errors go to the message box. */
export async function busy(btn: HTMLButtonElement, msgEl: Element | null, work: () => Promise<void>) {
  const label = btn.textContent
  btn.disabled = true
  btn.textContent = 'Please wait…'
  hideMessage(msgEl)
  try {
    await work()
  } catch (e) {
    showMessage(msgEl, (e as Error).message)
  } finally {
    btn.disabled = false
    btn.textContent = label
  }
}
