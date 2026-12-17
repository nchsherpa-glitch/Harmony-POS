// Showing an own picture: the tiny blurred preview at once, then the sharp picture fades in once it has loaded.
import type { Api } from './api'

const loaded = new Map<string, { url: string; until: number }>()

export function showPicture(el: HTMLElement, api: Api, path: string | null, tiny: string | null): void {
  el.innerHTML = ''
  el.classList.toggle('has-pic', !!path)
  if (!path || !tiny) return
  const blur = document.createElement('div'); blur.className = 'pic-tiny'
  blur.style.backgroundImage = `url("${tiny}")`
  const sharp = document.createElement('div'); sharp.className = 'pic-full'
  el.append(blur, sharp)
  // The till redraws on every tap: a picture already seen goes straight in, with no fade each time.
  const seen = loaded.get(path)
  if (seen && seen.until > Date.now()) { sharp.style.backgroundImage = `url("${seen.url}")`; sharp.classList.add('shown', 'now'); return }
  api.lookUrl(path).then((url) => {
    const img = new Image()
    img.onload = () => { loaded.set(path, { url, until: Date.now() + 20 * 3600 * 1000 }); sharp.style.backgroundImage = `url("${url}")`; sharp.classList.add('shown') }
    img.src = url
  }).catch(() => { /* the blurred preview stays: better than nothing */ })
}

/** For a picture just chosen on this Mac (not stored yet). */
export function showLocalPicture(el: HTMLElement, blob: Blob, tiny: string): () => void {
  el.innerHTML = ''
  el.classList.add('has-pic')
  const blur = document.createElement('div'); blur.className = 'pic-tiny'
  blur.style.backgroundImage = `url("${tiny}")`
  const sharp = document.createElement('div'); sharp.className = 'pic-full'
  el.append(blur, sharp)
  const url = URL.createObjectURL(blob)
  const img = new Image()
  img.onload = () => { sharp.style.backgroundImage = `url("${url}")`; sharp.classList.add('shown') }
  img.src = url
  return () => URL.revokeObjectURL(url)
}
