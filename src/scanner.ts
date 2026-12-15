// Scanning voucher and gift card QR codes with the device's camera. Nothing is sent anywhere: the picture is read on
// the device and only the code goes into the box, as if it had been typed.
import jsQR from 'jsqr'

export type CodePrefix = 'HV' | 'HGC'
const LETTER = '[2-9A-HJKMNP-Z]'  // the letters codes are made of (no 0, 1, I, L, O)
const PREFIXES: CodePrefix[] = ['HV', 'HGC']

/** A raw code, or a link/text containing one → 'PREFIX-XXXX-XXXX', or null. */
export function pickCode(text: string, prefix: CodePrefix): string | null {
  const t = (text ?? '').toUpperCase()
  const bare = t.replace(/[\s-]/g, '')
  if (new RegExp(`^${LETTER}{8}$`).test(bare)) return `${prefix}-${bare.slice(0, 4)}-${bare.slice(4)}`
  const m = new RegExp(`(?:^|[^A-Z0-9])${prefix}[\\s-]?(${LETTER}{4})[\\s-]?(${LETTER}{4})(?![A-Z0-9])`).exec(t)
  return m ? `${prefix}-${m[1]}-${m[2]}` : null
}

/** What the camera window says; kept apart so the messages are the same everywhere. */
export const SCAN_SAYS = {
  noCamera: 'No camera found.',
  refused: 'Camera permission was refused. You can still type the code.',
  notCode: 'That QR code is not a voucher or gift card code.',
}

/**
 * A "Scan" button for a code box. It opens a camera window, reads the picture about 5 times a second, puts the first
 * code it finds into the box (firing 'input' and then 'scanned' on the box), stops the camera and closes.
 */
export function scanButton(input: HTMLInputElement, only?: CodePrefix): HTMLButtonElement {
  const btn = document.createElement('button')
  btn.type = 'button'
  btn.className = 'secondary scan-btn'
  btn.textContent = 'Scan'
  btn.addEventListener('click', () => openScanner(input, only ? [only] : PREFIXES))
  input.insertAdjacentElement('afterend', btn)
  return btn
}

function openScanner(input: HTMLInputElement, prefixes: CodePrefix[]) {
  const bg = document.createElement('div')
  bg.className = 'scan-bg'
  bg.innerHTML = `<div class="scan card" role="dialog" aria-label="Scan a QR code">
      <h2>Scan the QR code</h2>
      <video playsinline muted></video>
      <div class="msg hidden" role="alert"></div>
      <button type="button" class="link scan-close" style="width:100%">Close</button>
    </div>`
  document.body.appendChild(bg)
  const video = bg.querySelector('video')!
  const msg = bg.querySelector('.msg')!
  const say = (text: string) => { msg.className = 'msg error'; msg.textContent = text }
  let stream: MediaStream | null = null
  let timer = 0
  const close = () => {
    window.clearInterval(timer)
    stream?.getTracks().forEach((t) => t.stop())
    bg.remove()
  }
  bg.querySelector('.scan-close')!.addEventListener('click', close)

  if (!navigator.mediaDevices?.getUserMedia) { say(SCAN_SAYS.noCamera); return }
  navigator.mediaDevices.getUserMedia({ video: { facingMode: 'environment' }, audio: false }).then((s) => {
    if (!bg.isConnected) { s.getTracks().forEach((t) => t.stop()); return }  // closed while asking
    stream = s
    video.srcObject = s
    void video.play().catch(() => undefined)
    const canvas = document.createElement('canvas')
    const ctx = canvas.getContext('2d', { willReadFrequently: true })!
    timer = window.setInterval(() => {
      const w = video.videoWidth, h = video.videoHeight
      if (!w || !h) return
      canvas.width = w; canvas.height = h
      ctx.drawImage(video, 0, 0, w, h)
      const found = jsQR(ctx.getImageData(0, 0, w, h).data, w, h, { inversionAttempts: 'dontInvert' })
      if (!found?.data) return
      const code = prefixes.map((p) => pickCode(found.data, p)).find((c) => c)
      if (!code) { say(SCAN_SAYS.notCode); return }
      close()
      input.value = code
      input.dispatchEvent(new Event('input', { bubbles: true }))
      input.dispatchEvent(new CustomEvent('scanned', { detail: code }))
    }, 200)
  }).catch((e: unknown) => {
    const name = (e as { name?: string })?.name
    say(name === 'NotAllowedError' || name === 'SecurityError' ? SCAN_SAYS.refused : SCAN_SAYS.noCamera)
  })
}
