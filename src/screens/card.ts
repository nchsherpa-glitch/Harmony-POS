import { SessionExpired, type Api, type CardChecked } from '../api'
import { formatKr } from '../money'
import { cheatBar } from '../fx'
import { esc, showMessage } from '../ui'

export interface CardFlow {
  api: Api
  token: string
  sale: { sale_id: string; order_no: number; total_ore: number }
  /** 'Still to pay' when gift cards already paid part of the order. */
  toPayLabel?: string
  /** The box inside the open pop-up window to draw into. */
  box: HTMLElement
  /** Continue with a card attempt that is already waiting (instead of starting a new one). */
  resumeAttempt?: string
  paid: () => void
  payCash: () => void
  /** The order was cancelled (unpaid); the basket can be kept for another try. */
  orderCancelled: () => void
  /** Close the pop-up without changing the order. */
  close: () => void
  expired: (e: SessionExpired) => void
}

const POLL_MS = 2000

/** Card payment on the SumUp reader. Only the server, after asking SumUp, can say a card payment went through. */
export function cardPayment(f: CardFlow) {
  const { api, token, sale, box } = f
  let attempt: string | null = f.resumeAttempt ?? null
  let timer: ReturnType<typeof setTimeout> | undefined
  let stopping = false
  const head = `<div class="muted">Order #${sale.order_no}</div><h2>Card</h2>
    <div class="total-row big"><span>${esc(f.toPayLabel ?? 'To pay')}</span><span>${formatKr(sale.total_ore)}</span></div>`
  const alive = () => box.isConnected

  // One moving bar for the whole wait; it is carried over each time the box is redrawn.
  let bar: ReturnType<typeof cheatBar> | null = null
  function show(body: string) {
    if (!alive()) return null
    box.innerHTML = head + body + '<div class="msg hidden" role="alert"></div>'
    const wait = box.querySelector('.card-wait')
    if (wait) { bar ??= cheatBar(wait as HTMLElement, 20000); wait.querySelector('.spinner')?.replaceWith(bar.el) }
    else if (bar) { bar.fail(); bar = null }
    return box.querySelector('.msg')
  }

  function fail(e: unknown): boolean {
    if (e instanceof SessionExpired) { clearTimeout(timer); f.expired(e); return true }
    return false
  }

  async function start() {
    stopping = false
    show('<div class="card-wait"><div class="spinner"></div><p>Sending the amount to the card reader…</p></div>')
    try {
      const r = await api.cardStart(token, sale.sale_id)
      attempt = r.attempt_id
      if (r.status === 'failed') return ended({ status: 'failed', sale_id: sale.sale_id }, r.message)
      waiting()
    } catch (e) {
      if (fail(e)) return
      const msg = ended(null, '')
      showMessage(msg, (e as Error).message)
    }
  }

  function waiting(note = '') {
    const msg = show(`
      <div class="card-wait"><div class="spinner"></div>
        <p class="card-ask">${stopping ? 'Stopping the card reader…' : 'Ask the customer to tap, insert or swipe their card on the reader.'}</p>
        <p class="hint" id="card-note">${esc(note)}</p></div>
      ${stopping ? '' : '<button class="link" id="card-stop" style="width:100%">Cancel card payment</button>'}`)
    box.querySelector('#card-stop')?.addEventListener('click', async (ev) => {
      ;(ev.currentTarget as HTMLButtonElement).disabled = true
      try {
        await api.cardCancel(token, attempt!)
        stopping = true
        waiting()
      } catch (e) {
        if (!fail(e)) showMessage(msg, (e as Error).message)
      }
    })
    clearTimeout(timer)
    timer = setTimeout(check, POLL_MS)
  }

  async function check() {
    if (!alive() || !attempt) return
    let r: CardChecked
    try {
      r = await api.cardCheck(token, attempt)
    } catch (e) {
      if (fail(e)) return
      // Keep asking: the customer may still be paying. Never guess the result.
      const note = box.querySelector('#card-note')
      if (note) note.textContent = `${(e as Error).message} Still checking…`
      timer = setTimeout(check, POLL_MS * 2)
      return
    }
    if (!alive()) return
    if (r.status === 'successful') { f.paid(); return }
    if (r.status === 'pending') { timer = setTimeout(check, POLL_MS); return }
    ended(r, '')
  }

  /** The attempt is over without payment (or could not start). Offer the next step. */
  function ended(r: CardChecked | null, message: string) {
    clearTimeout(timer)
    if (r?.mismatch) {
      const msg = show(`<div class="msg error" id="why">SumUp charged a different amount than this order, so the order is NOT paid.
        Do not hand over the food. Ask a manager to refund that card payment in the SumUp app, then take payment again.</div>
        <button class="secondary" id="card-close" style="width:100%;margin-top:12px">Close</button>`)
      box.querySelector('#card-close')?.addEventListener('click', f.close)
      return msg
    }
    const text = message
      || (r?.status === 'cancelled' ? 'The card payment was cancelled. Nothing was charged.'
        : r?.status === 'failed' ? 'The card payment did not go through (declined or not completed). Nothing was charged.'
        : 'The card payment could not be started.')
    const msg = show(`
      <div class="msg error" id="why">${esc(text)}</div>
      <button class="primary" id="card-again">Try card again</button>
      <button class="secondary" id="card-cash" style="width:100%;margin-top:10px">Pay cash instead</button>
      <button class="link" id="card-cancel-order" style="width:100%">Cancel order payment</button>`)
    box.querySelector('#card-again')!.addEventListener('click', start)
    box.querySelector('#card-cash')!.addEventListener('click', f.payCash)
    box.querySelector('#card-cancel-order')!.addEventListener('click', async () => {
      try { await api.cancelSale(token, sale.sale_id) } catch (e) { if (!fail(e)) showMessage(msg, (e as Error).message); return }
      f.orderCancelled()
    })
    return msg
  }

  if (attempt) waiting('Checking a card payment that was already started…')
  else start()
}
