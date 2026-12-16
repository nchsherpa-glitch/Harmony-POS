// The customer screen: a window of its own on the second monitor. No sign-in, no database: it only shows what the till sends.
import { welcomeView, type DisplayDiscount, type DisplayView } from '../display'
import { customerLink, visibleView } from '../displayLink'
import { formatKr } from '../money'
import { esc } from '../ui'

const neg = (d: DisplayDiscount) => `<div class="cust-disc"><span>− ${esc(d.name)}</span><span>−${formatKr(d.amount_ore)}</span></div>`

export function customerHtml(v: DisplayView): string {
  switch (v.state) {
    case 'welcome':
      return `<div class="cust-full cust-welcome">
        <div class="cust-shop">${esc(v.shop)}</div>
        <div class="cust-big">Velkommen · Welcome</div>
        ${v.menu.length ? `<div class="cust-menu">${v.menu.map((d) => `<div class="cust-dish">
          <div class="cust-dish-head"><span>${esc(d.name)}</span><span>${formatKr(d.price_ore)}</span></div>
          <div class="cust-recipe">${esc(d.recipe)}</div></div>`).join('')}</div>` : ''}
        ${v.footer ? `<div class="cust-footer">${esc(v.footer)}</div>` : ''}
      </div>`
    case 'order':
      return `<div class="cust-order">
        <div class="cust-head">${esc(v.shop)}</div>
        <div class="cust-lines">
          ${v.lines.map((l) => `<div class="cust-line">
            <div class="cust-line-main"><span>${l.qty > 1 ? `${l.qty} × ` : ''}${esc(l.title)}</span><span>${formatKr(l.amount_ore)}</span></div>
            ${l.recipe ? `<div class="cust-recipe">${esc(l.recipe)}</div>` : ''}
            ${l.details.map((d) => `<div class="cust-detail">${esc(d)}</div>`).join('')}
            ${l.discounts.map(neg).join('')}
          </div>`).join('')}
          ${v.discounts.map(neg).join('')}
        </div>
        <div class="cust-total"><div class="cust-total-row"><span>I alt · Total</span><span>${formatKr(v.total_ore)}</span></div>
          <div class="cust-vat">incl. moms ${formatKr(v.vat_ore)}</div></div>
      </div>`
    case 'paying': {
      const gifts = v.gifts.length > 0
      return `<div class="cust-full cust-paying">
        <div class="cust-head">${esc(v.shop)}</div>
        ${gifts ? `<div class="cust-gifts">${v.gifts.map((g) => `<div class="cust-disc"><span>${esc(g.name)}</span><span>−${formatKr(g.amount_ore)}</span></div>`).join('')}</div>` : ''}
        <div class="cust-label">${gifts ? 'Mangler · Still to pay' : 'At betale · To pay'}</div>
        <div class="cust-amount">${formatKr(v.to_pay_ore)}</div>
        ${v.method === 'card' ? '<div class="cust-note">Betal på kortterminalen · Please pay on the card reader</div>' : ''}
        ${v.method === 'cash' && v.given_ore !== null && v.change_ore !== null ? `
          <div class="cust-cash"><span>Betalt · Paid</span><span>${formatKr(v.given_ore)}</span></div>
          <div class="cust-label">Byttepenge · Change</div><div class="cust-amount cust-change">${formatKr(v.change_ore)}</div>` : ''}
      </div>`
    }
    case 'thanks':
      return `<div class="cust-full cust-thanks">
        <div class="cust-big">Tak! · Thank you!</div>
        <div class="cust-label">Ordre · Order #${Number(v.order_no)}</div>
        ${v.change_ore ? `<div class="cust-label">Byttepenge · Change</div><div class="cust-amount cust-change">${formatKr(v.change_ore)}</div>` : ''}
        <div class="cust-shop small">${esc(v.shop)}</div>
      </div>`
  }
}

export function customerScreen(): void {
  document.body.classList.add('cust')
  document.title = 'Harmony – customer screen'
  const app = document.getElementById('app')!
  let latest: DisplayView = welcomeView('Harmony', null)
  let thanks: DisplayView | null = null
  let thanksAt = 0
  let heard = false
  let shown = ''
  const render = () => {
    const html = customerHtml(visibleView(latest, thanks, thanksAt, Date.now())) +
      (heard ? '' : '<div class="cust-hint">Drag this window to the customer screen and press ⌃⌘F for full screen.</div>')
    if (html === shown) return
    shown = html
    app.innerHTML = html
    const lines = app.querySelector<HTMLElement>('.cust-lines')
    if (lines) lines.scrollTop = lines.scrollHeight
  }
  customerLink((v) => {
    heard = true
    if (v.state === 'thanks') { thanks = v; thanksAt = Date.now() }
    else if (v.state !== 'welcome') thanks = null
    latest = v
    render()
  })
  setInterval(render, 1000)
  render()
}
