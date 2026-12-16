// The till and the customer window talk inside the Mac over a BroadcastChannel. The till always sends a full view,
// and answers a newly opened customer window with the last one, so the customer screen is never out of step.
import { welcomeView, type DisplayView } from './display'

export const CHANNEL = 'harmony-customer-display'
export const THANKS_MS = 10_000

type Msg = { type: 'hello' } | { type: 'view'; view: DisplayView }

let till: { ch: BroadcastChannel; last: DisplayView | null } | null = null

/** One shared channel per till page. */
export function tillLink(): { send(v: DisplayView): void } {
  if (!till) {
    const ch = new BroadcastChannel(CHANNEL)
    const t = { ch, last: null as DisplayView | null }
    ch.onmessage = (ev: MessageEvent<Msg>) => {
      if (ev.data?.type === 'hello' && t.last) ch.postMessage({ type: 'view', view: t.last } satisfies Msg)
    }
    till = t
  }
  const t = till
  return {
    send(v) {
      t.last = v
      try { t.ch.postMessage({ type: 'view', view: v } satisfies Msg) } catch { /* the customer screen is optional */ }
    },
  }
}

/** For tests: forget the till's channel. */
export function closeTillLink() { till?.ch.close(); till = null }

export function customerLink(onView: (v: DisplayView) => void): { close(): void } {
  const ch = new BroadcastChannel(CHANNEL)
  ch.onmessage = (ev: MessageEvent<Msg>) => { if (ev.data?.type === 'view') onView(ev.data.view) }
  ch.postMessage({ type: 'hello' } satisfies Msg)
  return { close: () => ch.close() }
}

/** Thank you stays up for 10 seconds unless a new order starts; a Welcome from the till waits until then. */
export function visibleView(latest: DisplayView, thanks: DisplayView | null, thanksAt: number, now: number): DisplayView {
  const fresh = now - thanksAt < THANKS_MS
  if (thanks && latest.state === 'welcome' && fresh) return thanks
  if (latest.state === 'thanks' && !fresh) return welcomeView(latest.shop, null)
  return latest
}

export function openCustomerWindow(): void {
  window.open(location.pathname + '?customer=1', 'harmony-customer', 'popup,width=1024,height=768')
}
