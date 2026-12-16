import { afterEach, describe, expect, it, vi } from 'vitest'
import { closeTillLink, customerLink, tillLink, visibleView } from '../src/displayLink'
import { thanksView, welcomeView, type DisplayView } from '../src/display'

const orderView: DisplayView = { state: 'order', shop: 'KTM', lines: [{ qty: 1, title: 'Burger', details: [], recipe: '', amount_ore: 8500, discounts: [] }],
  discounts: [], total_ore: 8500, vat_ore: 1700 }
const tick = () => new Promise((r) => setTimeout(r, 30))
const opened: { close(): void }[] = []
afterEach(() => { opened.splice(0).forEach((c) => c.close()); closeTillLink() })

describe('the link between the till and the customer window', () => {
  it('a customer window opened late gets the current view', async () => {
    tillLink().send(orderView)
    const spy = vi.fn()
    opened.push(customerLink(spy))
    await tick()
    expect(spy).toHaveBeenLastCalledWith(orderView)
  })

  it('every send reaches the customer', async () => {
    const spy = vi.fn()
    opened.push(customerLink(spy))
    await tick()
    tillLink().send(welcomeView('KTM', null))
    tillLink().send(orderView)
    await tick()
    expect(spy).toHaveBeenLastCalledWith(orderView)
  })

  it('a customer window with no till open just waits', async () => {
    const spy = vi.fn()
    opened.push(customerLink(spy))
    await tick()
    expect(spy).not.toHaveBeenCalled()
  })
})

describe('visibleView', () => {
  const thanks = thanksView('KTM', 12, 6400)
  const welcome = welcomeView('KTM', null)
  it('keeps Thank you over Welcome for 10 seconds', () => {
    expect(visibleView(welcome, thanks, 1000, 1000 + 9999)).toBe(thanks)
    expect(visibleView(welcome, thanks, 1000, 1000 + 10000)).toBe(welcome)
  })
  it('lets a new order replace Thank you at once', () => {
    expect(visibleView(orderView, thanks, 1000, 1001)).toBe(orderView)
  })
  it('goes back to Welcome after 10 seconds even if the till sends nothing more', () => {
    expect(visibleView(thanks, thanks, 1000, 1000 + 9999)).toBe(thanks)
    expect(visibleView(thanks, thanks, 1000, 1000 + 10000)).toEqual(welcomeView('KTM', null))
  })
  it('shows the latest view when there was no thank you', () => {
    expect(visibleView(welcome, null, 0, 5)).toBe(welcome)
  })
})
