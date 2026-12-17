// Small helpers that make the app feel instant: skeleton screens, the cheating bar, instant taps,
// search timing, and shrinking pictures before upload.

/** Grey shimmering shapes the size of what is coming. */
export function skeleton(shape: 'lines' | 'table' | 'tiles' | 'form', n = shape === 'tiles' ? 8 : shape === 'table' ? 6 : 4): string {
  const k = Array.from({ length: n })
  const body = shape === 'table'
    ? `<div class="skel skel-title"></div>${k.map(() => '<div class="skel-row"><span class="skel"></span><span class="skel"></span><span class="skel"></span></div>').join('')}`
    : shape === 'tiles'
      ? `<div class="skel-tiles">${k.map(() => '<div class="skel skel-tile"></div>').join('')}</div>`
      : shape === 'form'
        ? `<div class="skel skel-title"></div>${k.map(() => '<div class="skel skel-label"></div><div class="skel skel-input"></div>').join('')}`
        : `<div class="skel skel-title"></div>${k.map(() => '<div class="skel skel-line"></div>').join('')}`
  return `<div class="card skel-card" aria-busy="true" aria-label="Loading">${body}</div>`
}

/** How far the cheating bar is (0–0.9) after waiting elapsedMs for something that usually takes about expectedMs. */
export function cheatProgress(elapsedMs: number, expectedMs: number): number {
  // Fast at first, then ever slower: never stops and never reaches 90 % (about 57 % at the usual time).
  const t = Math.max(0, elapsedMs)
  return 0.9 * t / (t + Math.max(1, expectedMs) / (Math.E - 1))
}

/** A thin bar that keeps moving while we wait; done() fills it, fail() takes it away. */
export function cheatBar(host: HTMLElement, expectedMs = 1500): { el: HTMLElement; done(): void; fail(): void } {
  const bar = document.createElement('div')
  bar.className = 'cheat-bar'
  bar.setAttribute('role', 'progressbar'); bar.setAttribute('aria-label', 'Working')
  bar.innerHTML = '<span></span>'
  const fill = bar.firstElementChild as HTMLElement
  host.appendChild(bar)
  const start = performance.now()
  let running = true
  const step = () => {
    if (!running || (!bar.isConnected && performance.now() - start > 200)) return  // its screen is gone
    fill.style.width = `${(cheatProgress(performance.now() - start, expectedMs) * 100).toFixed(1)}%`
    requestAnimationFrame(step)
  }
  step()
  return {
    el: bar,
    done() { running = false; fill.style.width = '100%'; setTimeout(() => bar.remove(), 250) },
    fail() { running = false; bar.remove() },
  }
}

/** Shows a cheating bar at the top only when p is still going after afterMs. */
export async function slowLoad<T>(p: Promise<T>, host: HTMLElement = document.body, afterMs = 400): Promise<T> {
  let bar: { done(): void; fail(): void } | null = null
  const t = setTimeout(() => {
    bar = cheatBar(host)
    if (host === document.body) (document.body.lastElementChild as HTMLElement).classList.add('top')
  }, afterMs)
  try { const v = await p; clearTimeout(t); (bar as { done(): void } | null)?.done(); return v }
  catch (e) { clearTimeout(t); (bar as { fail(): void } | null)?.fail(); throw e }
}

/** Instant tap: show the change now; if the database says no, put it back and say why. */
export async function instant<T>(apply: () => void, revert: () => void, call: () => Promise<T>, onError: (msg: string) => void): Promise<T | undefined> {
  apply()
  try { return await call() } catch (e) { revert(); onError((e as Error).message); return undefined }
}

/** Runs fn once typing has paused for ms, with the last arguments. */
export function debounce<A extends unknown[]>(fn: (...a: A) => void, ms: number): (...a: A) => void {
  let t: ReturnType<typeof setTimeout> | undefined
  return (...a: A) => { clearTimeout(t); t = setTimeout(() => fn(...a), ms) }
}

export const STALE: unique symbol = Symbol('stale')
/** Only the newest call's answer counts; answers to older calls come back as STALE. */
export function latestOnly<A extends unknown[], R>(fn: (...a: A) => Promise<R>): (...a: A) => Promise<R | typeof STALE> {
  let n = 0
  return async (...a: A) => { const mine = ++n; const r = await fn(...a); return mine === n ? r : STALE }
}

const fold = (s: string) => s.toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '')
/** Search match: ignores capitals and accents; an empty search matches everything. */
export function matches(text: string, query: string): boolean {
  const q = fold(query.trim())
  return !q || fold(text).includes(q)
}

const UNREADABLE = "Can't read this picture — choose a JPEG or PNG."
async function bitmap(file: Blob): Promise<ImageBitmap> {
  try { return await createImageBitmap(file) } catch { throw new Error(UNREADABLE) }
}
function toJpeg(img: ImageBitmap, w: number, quality: number): Promise<Blob> {
  const scale = Math.min(1, w / img.width)
  const c = document.createElement('canvas')
  c.width = Math.max(1, Math.round(img.width * scale)); c.height = Math.max(1, Math.round(img.height * scale))
  c.getContext('2d')!.drawImage(img, 0, 0, c.width, c.height)
  return new Promise((ok, bad) => c.toBlob((b) => b ? ok(b) : bad(new Error(UNREADABLE)), 'image/jpeg', quality))
}
/** The picture as a JPEG at most maxW wide, ready to upload. */
export async function shrinkPicture(file: Blob, maxW = 2400, quality = 0.82): Promise<Blob> {
  return toJpeg(await bitmap(file), maxW, quality)
}
/** A tiny version (w pixels wide) as text, shown blurred while the real picture loads. */
export async function tinyPicture(file: Blob, w = 24): Promise<string> {
  const blob = await toJpeg(await bitmap(file), w, 0.6)
  return new Promise((ok, bad) => { const r = new FileReader(); r.onload = () => ok(String(r.result)); r.onerror = () => bad(new Error(UNREADABLE)); r.readAsDataURL(blob) })
}

/** Once, at start: whenever skeleton shapes stay on screen longer than afterMs, a cheating bar runs along the top
 *  until they are gone. One place covers every screen. */
export function watchBusy(afterMs = 400): void {
  let bar: { done(): void; fail(): void } | null = null
  let t: ReturnType<typeof setTimeout> | undefined
  const busyNow = () => document.querySelector('[aria-busy="true"]') !== null
  const check = () => {
    if (busyNow()) {
      if (!bar && t === undefined) t = setTimeout(() => { t = undefined; if (busyNow() && !bar) { bar = cheatBar(document.body); document.body.lastElementChild?.classList.add('top') } }, afterMs)
    } else {
      clearTimeout(t); t = undefined
      bar?.done(); bar = null
    }
  }
  new MutationObserver(check).observe(document.body, { childList: true, subtree: true })
}

/** A search box for a back-office list; put listSearchNone() after the list. */
export const listSearchBox = (label: string) =>
  `<input class="list-search" type="search" placeholder="${label}" aria-label="${label}" autocomplete="off" />`
export const listSearchNone = () => '<p class="list-none muted" hidden>Nothing matches.</p>'

/** Hides the rows that do not match the box's words, as you type. */
export function filterRows(root: ParentNode, rows: string, keep?: { q: string }): void {
  const box = root.querySelector<HTMLInputElement>('.list-search')
  if (!box) return
  if (keep) box.value = keep.q
  const none = root.querySelector<HTMLElement>('.list-none')
  const run = () => {
    const all = [...root.querySelectorAll<HTMLElement>(rows)]
    let n = 0
    for (const r of all) { const ok = matches(r.textContent ?? '', box.value); r.hidden = !ok; if (ok) n++ }
    if (none) none.hidden = n > 0 || !all.length
  }
  box.addEventListener('input', () => { if (keep) keep.q = box.value; run() })
  run()
}
