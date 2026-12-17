import { can } from '../perms'
import { tileClass } from '../tileColour'
import { recipeList } from '../recipe'
import { menuSections } from '../menuSections'
import { buildView, guestMenu, thanksView, welcomeView, type PayState } from '../display'
import { openCustomerWindow, tillLink } from '../displayLink'
import { SessionExpired, type GiftReason, type Api, type CardStatus, type CreatedSale, type Discount, type Membership, type Menu, type MenuItem, type OpenCardAttempt, type Staff, type StaffSession, type StoreSettings } from '../api'
import { describeLine, isGiftLine, lineUnitOre, pricedBasket, toSalePayload, type BasketChoice, type BasketLine } from '../basket'
import { danishDate, defaultValidUntil, GIFT_MAX, giftCardLabel } from '../giftcard'
import { businessDay } from '../refund'
import { scanButton } from '../scanner'
import { discountLabel, MAX_DISCOUNTS, toDiscountPayload, toDiscountReqs, type BasketDiscount } from '../discount'
import { formatKr, parseKr } from '../money'
import { esc, mount, showMessage } from '../ui'
import { matches, skeleton } from '../fx'
import { showPicture } from '../looks'
import { receiptScreen } from './receipt'
import { cardPayment } from './card'
import { ordersScreen } from './orders'
import { endOfDayScreen } from './zreport'

export interface SellNav {
  /** Staff ticket expired or staff wants to switch: back to the code screen. */
  toPin: (notice?: string) => void
}

type Dine = 'eat_in' | 'takeaway'

export async function sellScreen(api: Api, m: Membership, who: StaffSession, nav: SellNav) {
  const token = who.token!
  let menu: Menu
  let settings: StoreSettings
  let card: CardStatus | null = null
  let openCards: OpenCardAttempt[] = []
  let basket: BasketLine[] = []
  let dine: Dine = 'takeaway'
  let currentCat: string | null = null
  let menuScroll = 0
  let menuQuery = ''  // the till search: kept while the screen redraws
  // "/" jumps to the search box (unless you are typing somewhere else).
  const onSlash = (e: KeyboardEvent) => {
    const box = document.getElementById('menu-search') as HTMLInputElement | null
    if (!box) { document.removeEventListener('keydown', onSlash); return }
    if (e.key !== '/' || e.metaKey || e.ctrlKey || e.altKey) return
    if ((e.target as HTMLElement).closest?.('input, textarea, select, [contenteditable]') || document.getElementById('modal')) return
    e.preventDefault(); box.focus(); box.select()
  }
  document.addEventListener('keydown', onSlash)
  // The customer screen follows the till: what is being paid, and the calc the till itself last showed.
  const link = tillLink()
  let paying: PayState | null = null
  let lastCalc = { amounts: [] as number[], total_ore: 0, vat_ore: 0 }
  let nextKey = 1
  // Discounts on this order. An item discount follows its basket line (lineKey), wherever that line moves.
  type TillDiscount = BasketDiscount & { lineKey?: string; voucher_id?: string }
  let discounts: TillDiscount[] = []
  let presets: Discount[] = []
  let staff: Staff[] = []

  mount(skeleton('tiles', 12))
  try {
    ;[menu, settings] = await Promise.all([api.getMenu(m.store_id), api.getSettings(m.store_id)])
    // Card payments are optional: if they are not set up (or can't be checked), the till still sells for cash.
    ;[card, openCards, presets, staff] = await Promise.all([
      api.cardStatus(m.store_id).catch(() => null),
      api.openCardAttempts(m.store_id).catch(() => []),
      api.listDiscounts(m.store_id).catch(() => []),
      api.listStaff(m.store_id).catch(() => []),
    ])
  } catch (e) {
    mount('<div class="card narrow"><h1>Problem</h1><div class="msg error"></div><button class="link" id="back">← Back</button></div>')
    showMessage(document.querySelector('.msg'), (e as Error).message)
    document.getElementById('back')!.onclick = () => nav.toPin()
    return
  }
  const visibleCats = menu.categories.filter((c) => c.active && menu.items.some((i) => i.category_id === c.id))
  currentCat = visibleCats[0]?.id ?? null
  /** What the customer screen's Welcome lists. */
  const guest = guestMenu(menu, visibleCats.map((c) => c.id))

  const groupsFor = (itemId: string) =>
    menu.links.filter((l) => l.item_id === itemId)
      .map((l) => menu.groups.find((g) => g.id === l.group_id && g.active))
      .filter((g): g is NonNullable<typeof g> => !!g)
      .map((g) => ({ group: g, extras: menu.extras.filter((e) => e.group_id === g.id && e.active) }))
      .filter((x) => x.extras.length > 0)

  function handleError(e: unknown, msgEl: Element | null) {
    if (e instanceof SessionExpired) { closeModal(); toPin(e.message); return }
    showMessage(msgEl, (e as Error).message)
  }

  // ---------------- Discounts ----------------
  /** The discounts as create_sale wants them: item discounts point at their line's place in the basket. */
  function liveDiscounts(): BasketDiscount[] {
    if (!basket.length) discounts = []
    discounts = discounts.filter((d) => !d.lineKey || basket.some((l) => l.key === d.lineKey))
    return discounts.map(({ lineKey, voucher_id, ...d }) =>
      (lineKey ? { ...d, line: basket.findIndex((l) => l.key === lineKey) } : d) as BasketDiscount)
  }
  /** Same rule as the database; throws 'nothing left to discount'. */
  const priced = () => pricedBasket(basket, menu, toDiscountReqs(liveDiscounts()), settings.tax_rate)
  const hasFood = () => basket.some((l) => !isGiftLine(l))
  const giftLines = () => basket.filter(isGiftLine).length

  // ---------------- Main screen ----------------
  function draw(notice = '') {
    let calc = { amounts: [] as number[], perLine: [] as number[], total_ore: 0, vat_ore: 0 }
    let warn = ''
    for (;;) {
      try { calc = priced(); break } catch {
        // A smaller order can leave nothing for the last discount: take it off and say so.
        discounts.pop(); warn = 'There was nothing left to discount, so the last discount was taken off.'
      }
    }
    const totals = { total_ore: calc.total_ore, vat_ore: calc.vat_ore }
    lastCalc = { amounts: calc.amounts, total_ore: calc.total_ore, vat_ore: calc.vat_ore }
    if (!document.getElementById('modal')) paying = null
    const discRow = (d: TillDiscount, i: number) => `<div class="disc-row">
        <span>− ${esc(d.name)} <span class="muted">${discountLabel(d.kind, d.value)}</span></span>
        <span>−${formatKr(calc.amounts[i] ?? 0)} <button class="link" data-undisc="${i}" aria-label="Remove discount">×</button></span>
      </div>`
    const now = new Date()
    const pad = (n: number) => String(n).padStart(2, '0')
    const stamp = `${pad(now.getDate())}.${pad(now.getMonth() + 1)}.${now.getFullYear()} ${pad(now.getHours())}:${pad(now.getMinutes())}`
    const typing = document.activeElement?.id === 'menu-search'
    const root = mount(`
      <div class="sell">
        <section class="menu-panel">
          <div class="menu-bg" aria-hidden="true"></div>
          <div class="cat-tabs">
            <div class="menu-search-wrap">
              <input id="menu-search" type="search" placeholder="Search the menu  ( / )" aria-label="Search the menu" autocomplete="off" />
              <button type="button" class="ghost" id="menu-search-clear" aria-label="Clear the search" hidden>×</button>
            </div>
            ${visibleCats.map((c) => `<button class="cat-tab ${c.id === currentCat ? 'on' : ''}" data-cat="${esc(c.id)}">${esc(c.name)}</button>`).join('')}
          </div>
          ${visibleCats.length ? '' : '<p class="hint">The menu is empty. A manager can add items in the Back office → Menu.</p>'}
          ${menuSections(menu.items, visibleCats).map((sec) => `<section class="menu-sec" id="sec-${esc(sec.cat_id)}" data-sec="${esc(sec.cat_id)}">
            <h3>${esc(sec.name)}</h3>
            <div class="item-grid">
              ${sec.items.map((i) => `<button class="item-btn ${tileClass(i.colour, sec.colour, sec.shade)} ${i.active ? '' : 'soldout'}" data-item="${esc(i.id)}" ${i.active ? '' : 'disabled'}>
                  <span class="item-name">${esc(i.name)}</span>
                  <span class="item-price">${i.active ? formatKr(i.price_ore) : 'Sold out'}</span>
                </button>`).join('')}
            </div>
          </section>`).join('')}
          <p class="hint" id="menu-none" hidden>No items match. <button type="button" class="link" id="menu-none-clear">Clear the search</button></p>
        </section>
        <aside class="order-panel sell-basket">
          <div class="who"><b>${esc(who.member_name)}</b> · ${stamp}</div>
          <div class="seg">
            <button class="${dine === 'eat_in' ? 'on' : ''}" data-dine="eat_in">Eat in</button>
            <button class="${dine === 'takeaway' ? 'on' : ''}" data-dine="takeaway">Takeaway</button>
          </div>
          ${openCards.map((a) => `<div class="msg error open-card">Card payment for order #${a.order_no} (${formatKr(a.amount_ore)}) was not finished.
            <button class="link" data-resume="${esc(a.id)}">Check it now</button></div>`).join('')}
          <div class="basket-lines">
            ${basket.length ? basket.map((l) => {
              const d = describeLine(l, menu)
              return `<div class="bline">
                <div class="bline-main">
                  <div><b>${esc(d.title)}</b>${d.details.map((x) => `<div class="muted">${esc(x)}</div>`).join('')}</div>
                  <div class="bline-price">${formatKr(lineUnitOre(l, menu) * l.qty)}</div>
                </div>
                <div class="qty">${isGiftLine(l) ? `<button class="link" data-dec="${l.key}">Remove</button>` : `
                  <button class="link line-disc" data-ldisc="${l.key}">Discount</button>
                  <button data-dec="${l.key}" aria-label="One less">−</button><span>${l.qty}</span><button data-inc="${l.key}" aria-label="One more">+</button>`}
                </div>
                ${discounts.map((d, i) => (d.lineKey === l.key ? discRow(d, i) : '')).join('')}
              </div>`
            }).join('') : '<p class="hint">Tap items to add them.</p>'}
            ${discounts.map((d, i) => (d.lineKey ? '' : discRow(d, i))).join('')}
          </div>
          <div class="gift-row">
            <button class="secondary" id="giftcard" ${giftLines() >= GIFT_MAX ? 'disabled' : ''}>Gift card</button>
            <button class="secondary" id="checkgift">Check gift card</button>
            <button class="secondary" id="discount" ${hasFood() ? '' : 'disabled'}>Discount</button>
          </div>
          <div class="total-bar">
            <div class="total-row"><span>Total</span><span id="total">${formatKr(totals.total_ore)}</span></div>
            <div class="vat-line">incl. moms ${formatKr(totals.vat_ore)}</div>
          </div>
          <div class="msg ${notice ? 'ok' : 'hidden'}">${esc(notice)}</div>
          ${warn ? `<div class="msg error">${esc(warn)}</div>` : ''}
          <div class="pay-row">
            <button class="primary" id="cash" ${basket.length ? '' : 'disabled'}>Cash</button>
            <button class="primary" id="card" ${basket.length && cardReady() ? '' : 'disabled'}>Card</button>
            ${giftLines() ? '' : `<button class="primary" id="giftpay" ${basket.length ? '' : 'disabled'}>Gift card</button>`}
          </div>
          ${cardReady() ? '' : '<div class="hint reader-hint">Card: no reader set up yet (Back office → Card reader)</div>'}
          <div class="till-links">
            ${can(who.member_perms, 'orders_today') || can(who.member_perms, 'orders_past') ? '<button class="tl" id="orders">Orders &amp; refunds</button>' : ''}
            <button class="tl" id="eod">End of day</button>
            <button class="tl" id="switch">Switch user</button>
            ${basket.length ? '<button class="tl" id="clear">Clear order</button>' : ''}
            <button class="tl" id="custscreen">Customer screen</button>
          </div>
        </aside>
      </div>`)

    // The menu scrolls on its own; the tab of the section at the top lights up, and keeps its place between redraws.
    const panel = root.querySelector<HTMLElement>('.menu-panel')!
    showPicture(root.querySelector<HTMLElement>('.menu-bg')!, api, settings.menu_bg_path ?? null, settings.menu_bg_tiny ?? null)
    panel.scrollTop = menuScroll
    const lightTab = () => {
      const top = panel.getBoundingClientRect().top + (root.querySelector<HTMLElement>('.cat-tabs')?.offsetHeight ?? 0) + 80
      let on = visibleCats[0]?.id ?? null
      root.querySelectorAll<HTMLElement>('[data-sec]').forEach((s) => { if (s.getBoundingClientRect().top <= top) on = s.dataset.sec! })
      currentCat = on
      root.querySelectorAll<HTMLElement>('[data-cat]').forEach((t) => t.classList.toggle('on', t.dataset.cat === on))
    }
    panel.addEventListener('scroll', () => { menuScroll = panel.scrollTop; lightTab() })

    // Search: narrows every category at once, ignoring capitals and accents.
    const search = root.querySelector<HTMLInputElement>('#menu-search')!
    const clearBtn = root.querySelector<HTMLElement>('#menu-search-clear')!
    const applySearch = () => {
      let n = 0
      root.querySelectorAll<HTMLElement>('.menu-sec').forEach((sec) => {
        let k = 0
        sec.querySelectorAll<HTMLElement>('.item-btn').forEach((b) => {
          const ok = matches(b.querySelector('.item-name')?.textContent ?? '', menuQuery)
          b.hidden = !ok; if (ok) k++
        })
        sec.hidden = k === 0; n += k
      })
      root.querySelector<HTMLElement>('#menu-none')!.hidden = n > 0 || !visibleCats.length
      clearBtn.hidden = !menuQuery
    }
    const clearSearch = () => { menuQuery = ''; search.value = ''; applySearch(); search.focus() }
    search.value = menuQuery
    search.addEventListener('input', () => { menuQuery = search.value; applySearch() })
    search.addEventListener('keydown', (e) => { if (e.key === 'Escape') clearSearch() })
    clearBtn.addEventListener('click', clearSearch)
    root.querySelector('#menu-none-clear')!.addEventListener('click', clearSearch)
    applySearch()
    if (typing) { search.focus(); search.setSelectionRange(search.value.length, search.value.length) }

    root.querySelector('#orders')?.addEventListener('click', () => {
      if (basket.length && !confirm('Leave this order? The items in the basket will be cleared.')) return
      welcome()
      ordersScreen(api, m, who, { back: () => sellScreen(api, m, who, nav), toPin: nav.toPin })
    })
    root.querySelector('#eod')!.addEventListener('click', () => {
      if (basket.length && !confirm('Leave this order? The items in the basket will be cleared.')) return
      welcome()
      endOfDayScreen(api, m, who, { back: () => sellScreen(api, m, who, nav), toPin: nav.toPin })
    })
    root.querySelector('#switch')!.addEventListener('click', () => {
      if (basket.length && !confirm('Clear this order and switch user?')) return
      api.endStaffSession(token).catch(() => {})
      toPin()
    })
    root.querySelectorAll<HTMLButtonElement>('[data-cat]').forEach((b) =>
      b.addEventListener('click', () => {
        const sec = root.querySelector<HTMLElement>(`#sec-${CSS.escape(b.dataset.cat!)}`)
        if (!sec) return
        const tabs = root.querySelector<HTMLElement>('.cat-tabs')?.offsetHeight ?? 0
        panel.scrollTo({ top: sec.offsetTop - tabs - 8 })
        currentCat = b.dataset.cat!
        root.querySelectorAll<HTMLElement>('[data-cat]').forEach((t) => t.classList.toggle('on', t === b))
      }))
    root.querySelectorAll<HTMLButtonElement>('[data-dine]').forEach((b) =>
      b.addEventListener('click', () => { dine = b.dataset.dine as Dine; draw() }))
    root.querySelectorAll<HTMLButtonElement>('[data-item]').forEach((b) =>
      b.addEventListener('click', () => pickItem(menu.items.find((i) => i.id === b.dataset.item)!)))
    root.querySelectorAll<HTMLButtonElement>('[data-inc]').forEach((b) =>
      b.addEventListener('click', () => { const l = basket.find((x) => x.key === b.dataset.inc)!; if (l.qty < 99) l.qty++; draw() }))
    root.querySelectorAll<HTMLButtonElement>('[data-dec]').forEach((b) =>
      b.addEventListener('click', () => {
        const l = basket.find((x) => x.key === b.dataset.dec)!
        l.qty--
        if (l.qty <= 0) basket = basket.filter((x) => x !== l)
        draw()
      }))
    root.querySelector('#clear')?.addEventListener('click', () => { basket = []; discounts = []; draw() })
    root.querySelector('#discount')?.addEventListener('click', () => discountModal())
    root.querySelectorAll<HTMLButtonElement>('[data-ldisc]').forEach((b) => b.addEventListener('click', () => discountModal(b.dataset.ldisc)))
    root.querySelectorAll<HTMLButtonElement>('[data-undisc]').forEach((b) =>
      b.addEventListener('click', () => { discounts.splice(Number(b.dataset.undisc), 1); draw() }))
    root.querySelector('#cash')?.addEventListener('click', () => pay('cash'))
    root.querySelector('#card')?.addEventListener('click', () => pay('card'))
    root.querySelector('#giftpay')?.addEventListener('click', () => pay('giftcard'))
    root.querySelector('#giftcard')?.addEventListener('click', giftSellForm)
    root.querySelector('#checkgift')?.addEventListener('click', giftCheckForm)
    root.querySelectorAll<HTMLButtonElement>('[data-resume]').forEach((b) =>
      b.addEventListener('click', () => resumeCard(openCards.find((a) => a.id === b.dataset.resume)!)))
    root.querySelector('#custscreen')?.addEventListener('click', () => { openCustomerWindow(); show() })
    show()
  }

  function add(line: Omit<BasketLine, 'key' | 'qty'>) {
    // Same item with the same extras, leave-outs and choices just bumps the quantity (each gift card is its own line).
    const same = !line.giftcard && basket.find((b) => !b.giftcard && JSON.stringify([b.item_id, b.extras, b.remove, b.choices]) === JSON.stringify([line.item_id, line.extras, line.remove, line.choices]))
    if (same && same.qty < 99) same.qty++
    else basket.push({ ...line, key: String(nextKey++), qty: 1 })
    closeModal()
    draw()
  }

  // ---------------- Picking an item ----------------
  function pickItem(item: MenuItem) {
    if (item.kind === 'meal') return mealWizard(item)
    const groups = groupsFor(item.id)
    if (!groups.length && !recipeOf(item.id).length) return add({ item_id: item.id, extras: [], remove: [], choices: [] })
    extrasModal(item, (extras, remove) => add({ item_id: item.id, extras, remove, choices: [] }))
  }

  const recipeOf = (itemId: string) => recipeList(menu.items.find((i) => i.id === itemId)?.ingredients)

  /** Renders "No <ingredient>" chips for an item's recipe into `el` (nothing when it has no recipe); returns a getter for
   *  the ingredients left out, in recipe order. */
  function leaveOutChips(el: Element, itemId: string, chosen: string[] = []) {
    const recipe = recipeOf(itemId), picked = new Set(chosen)
    const draw = () => {
      el.innerHTML = recipe.length ? `<div class="leave-out"><h3>Leave out</h3><div class="chips">${recipe.map((r) =>
        `<button type="button" class="chip rm ${picked.has(r) ? 'on' : ''}" data-rm="${esc(r)}">No ${esc(r)}</button>`).join('')}</div></div>` : ''
      el.querySelectorAll<HTMLButtonElement>('[data-rm]').forEach((b) => b.addEventListener('click', () => {
        const r = b.dataset.rm!
        if (picked.has(r)) picked.delete(r); else picked.add(r)
        draw()
      }))
    }
    draw()
    return () => recipe.filter((r) => picked.has(r))
  }

  /** Renders tappable extras chips for an item into `el`; returns a getter for the chosen ids. */
  function extrasChips(el: Element, itemId: string, chosen: string[] = []) {
    const picked = new Set(chosen)
    const draw = () => {
      el.innerHTML = groupsFor(itemId).map(({ group, extras }) => `
        <div class="xgroup">
          <div class="muted">${esc(group.name)}${group.max_select ? ` (pick up to ${group.max_select})` : ''}</div>
          <div class="chips">${extras.map((e) => `<button type="button" class="chip ${picked.has(e.id) ? 'on' : ''}" data-x="${esc(e.id)}" data-g="${esc(group.id)}">
            ${esc(e.name)}${e.price_ore ? ` +${formatKr(e.price_ore)}` : ''}</button>`).join('')}</div>
        </div>`).join('')
      el.querySelectorAll<HTMLButtonElement>('[data-x]').forEach((b) => b.addEventListener('click', () => {
        const id = b.dataset.x!
        if (picked.has(id)) picked.delete(id)
        else {
          const g = menu.groups.find((x) => x.id === b.dataset.g)!
          const inGroup = menu.extras.filter((e) => e.group_id === g.id && picked.has(e.id))
          if (g.max_select === 1 && inGroup.length) picked.delete(inGroup[0].id)
          else if (g.max_select && inGroup.length >= g.max_select) return
          picked.add(id)
        }
        draw()
      }))
    }
    draw()
    // Keep the menu's order so identical orders match in the basket.
    return () => menu.extras.filter((e) => picked.has(e.id)).map((e) => e.id)
  }

  function extrasModal(item: MenuItem, done: (extras: string[], remove: string[]) => void) {
    const box = openModal(`
      <h2>${esc(item.name)}</h2>
      <div id="chips"></div>
      <div id="rm"></div>
      <button class="primary" id="ok">Add to order</button>
      <button class="link" id="cancel" style="width:100%">Cancel</button>`)
    const get = extrasChips(box.querySelector('#chips')!, item.id)
    const getRm = leaveOutChips(box.querySelector('#rm')!, item.id)
    box.querySelector('#ok')!.addEventListener('click', () => done(get(), getRm()))
    box.querySelector('#cancel')!.addEventListener('click', closeModal)
  }

  function mealWizard(meal: MenuItem) {
    const slots = menu.slots.filter((s) => s.meal_item_id === meal.id).sort((a, b) => a.sort - b.sort)
    const picks: (BasketChoice | null)[] = slots.map(() => null)
    let step = 0
    let getExtras: (() => string[]) | null = null
    let getRemove: (() => string[]) | null = null
    const keep = () => { if (picks[step]) { if (getExtras) picks[step]!.extras = getExtras(); if (getRemove) picks[step]!.remove = getRemove() } }

    const show = () => {
      const slot = slots[step]
      const opts = menu.options.filter((o) => o.slot_id === slot.id).sort((a, b) => a.sort - b.sort)
      const pick = picks[step]
      const box = openModal(`
        <div class="muted">${esc(meal.name)} · step ${step + 1} of ${slots.length}</div>
        <h2>Choose ${esc(slot.name.toLowerCase())}</h2>
        <div class="opt-grid">
          ${opts.map((o) => {
            const it = menu.items.find((i) => i.id === o.item_id)
            if (!it) return ''
            return `<button class="item-btn small ${pick?.item_id === it.id ? 'on' : ''} ${it.active ? '' : 'soldout'}" data-opt="${esc(it.id)}" ${it.active ? '' : 'disabled'}>
              <span class="item-name">${esc(it.name)}</span>
              <span class="item-price">${!it.active ? 'Sold out' : o.price_ore ? '+' + formatKr(o.price_ore) : 'included'}</span></button>`
          }).join('')}
        </div>
        <div id="chips"></div>
        <div id="rm"></div>
        <div class="row" style="margin-top:16px">
          <button class="link" id="back">${step === 0 ? 'Cancel' : '← Back'}</button>
          <button class="primary" id="next" style="margin-top:0" ${pick ? '' : 'disabled'}>${step === slots.length - 1 ? 'Add to order' : 'Next'}</button>
        </div>`)
      getExtras = pick ? extrasChips(box.querySelector('#chips')!, pick.item_id, pick.extras) : null
      getRemove = pick ? leaveOutChips(box.querySelector('#rm')!, pick.item_id, pick.remove) : null
      box.querySelectorAll<HTMLButtonElement>('[data-opt]').forEach((b) => b.addEventListener('click', () => {
        const same = picks[step]?.item_id === b.dataset.opt
        picks[step] = { slot_id: slot.id, item_id: b.dataset.opt!, extras: same ? picks[step]!.extras : [], remove: same ? picks[step]!.remove : [] }
        show()
      }))
      box.querySelector('#back')!.addEventListener('click', () => {
        if (step === 0) return closeModal()
        keep()
        step--; show()
      })
      box.querySelector('#next')!.addEventListener('click', () => {
        if (!picks[step]) return
        keep()
        if (step < slots.length - 1) { step++; show(); return }
        add({ item_id: meal.id, extras: [], remove: [], choices: picks as BasketChoice[] })
      })
    }
    if (!slots.length) return add({ item_id: meal.id, extras: [], remove: [], choices: [] })
    show()
  }

  // ---------------- Adding a discount ----------------
  /** Whole order, or one basket line when lineKey is given. */
  function discountModal(lineKey?: string) {
    const line = basket.find((l) => l.key === lineKey)
    // A ready-made discount goes on once per order (or once per item).
    const used = (p: Discount) => discounts.some((d) => d.source === 'preset' && d.discount_id === p.id && d.lineKey === lineKey)
    const list = presets.filter((p) => p.active && p.applies === (lineKey ? 'item' : 'order') && !used(p))
    const box = openModal(`
      <h2>${line ? `Discount on ${esc(describeLine(line, menu).title)}` : 'Discount on the order'}</h2>
      <div class="opt-grid">
        ${list.map((p) => `<button class="item-btn small disc-preset" data-preset="${esc(p.id)}">
          <span class="item-name">${esc(p.name)}</span><span class="item-price">${discountLabel(p.kind, p.value)}</span></button>`).join('')}
      </div>
      ${list.length ? '' : `<p class="hint">No ready-made ${lineKey ? 'item' : 'order'} discounts yet (Back office → Discounts).</p>`}
      <div class="row" style="margin-top:12px">
        ${lineKey ? '' : '<button class="secondary" id="voucher" style="margin-top:0">Voucher</button>'}
      </div>
      <div class="msg hidden" role="alert"></div>
      <button class="link" id="cancel" style="width:100%">Cancel</button>`)
    const msg = box.querySelector('.msg')
    box.querySelector('#cancel')!.addEventListener('click', closeModal)
    if (discounts.length >= MAX_DISCOUNTS) {
      showMessage(msg, `At most ${MAX_DISCOUNTS} discounts on one order.`)
      box.querySelectorAll<HTMLButtonElement>('.disc-preset, #voucher').forEach((b) => { b.disabled = true })
      return
    }
    box.querySelectorAll<HTMLButtonElement>('[data-preset]').forEach((b) => b.addEventListener('click', () => {
      const p = list.find((x) => x.id === b.dataset.preset)!
      addDiscount({ source: 'preset', discount_id: p.id, name: p.name, kind: p.kind, value: p.value, lineKey }, msg)
    }))
    box.querySelector('#voucher')?.addEventListener('click', () => voucherForm(box))
  }

  function addDiscount(d: TillDiscount, msg: Element | null) {
    discounts.push(d)
    try { priced() } catch {
      discounts.pop()
      return showMessage(msg, 'There is nothing left to discount on this order.')
    }
    closeModal(); draw()
  }

  const VOUCHER_SAYS = {
    unknown: 'That voucher code is not known.', expired: 'That voucher has expired.',
    used_up: 'That voucher has been used up.', off: 'That voucher is switched off.',
  }
  function voucherForm(box: HTMLElement) {
    box.innerHTML = `
      <h2>Voucher</h2>
      <label for="vcode">Voucher code</label>
      <input id="vcode" autocomplete="off" autocapitalize="characters" placeholder="HV-XXXX-XXXX" maxlength="20" />
      <button class="primary" id="vcheck">Use voucher</button>
      <div class="msg hidden" role="alert"></div>
      <button class="link" id="cancel" style="width:100%">Cancel</button>`
    const msg = box.querySelector('.msg.hidden')
    const input = box.querySelector<HTMLInputElement>('#vcode')!
    const go = box.querySelector<HTMLButtonElement>('#vcheck')!
    box.querySelector('#cancel')!.addEventListener('click', closeModal)
    input.addEventListener('keydown', (ev) => { if (ev.key === 'Enter') go.click() })
    scanButton(input, 'HV')
    input.addEventListener('scanned', () => go.click())
    go.addEventListener('click', async () => {
      const code = input.value.trim()
      if (!code) return showMessage(msg, 'Type the code from the voucher.')
      go.disabled = true
      try {
        const r = await api.checkVoucher(token, code)
        go.disabled = false
        if (!r.ok) return showMessage(msg, VOUCHER_SAYS[r.reason] ?? 'That voucher can\'t be used.')
        if (discounts.some((d) => d.voucher_id === r.voucher_id)) return showMessage(msg, 'That voucher is already on this order.')
        addDiscount({ source: 'voucher', code, name: r.name, kind: r.kind, value: r.value, voucher_id: r.voucher_id }, msg)
      } catch (e) { go.disabled = false; handleError(e, msg) }
    })
    input.focus()
  }

  // ---------------- Paying ----------------
  const cardReady = () => !!(card && card.key_set && card.merchant_set && card.reader_id)

  /** Saves the order on the server (which works out the real total), then takes cash or card. */
  async function pay(kind: 'cash' | 'card' | 'giftcard') {
    const box = openModal(`<h2>${kind === 'cash' ? 'Cash' : kind === 'card' ? 'Card' : 'Gift card'}</h2><p class="hint">Saving the order…</p><div class="msg hidden" role="alert"></div>`)
    let sale: CreatedSale
    try {
      sale = await api.createSale(token, dine, toSalePayload(basket), toDiscountPayload(liveDiscounts()))
    } catch (e) {
      handleError(e, box.querySelector('.msg'))
      box.insertAdjacentHTML('beforeend', '<button class="link" id="x" style="width:100%">Close</button>')
      box.querySelector('#x')!.addEventListener('click', closeModal)
      return
    }
    const shown = priced().total_ore
    const changed = shown !== sale.total_ore
    paying = { method: kind, to_pay_ore: sale.total_ore, gifts: [], given_ore: null }
    show()
    if (kind === 'cash') cashBox(box, sale, changed)
    else if (kind === 'card') cardBox(box, sale, changed)
    else giftPayBox(box, sale, changed)
  }

  /** After a paid order: clear the basket and show the receipt. */
  function paidDone(saleId: string, clearBasket = true, thanks?: { order_no: number; change_ore: number | null }) {
    closeModal()
    paying = null
    if (clearBasket && thanks) link.send(thanksView(m.store_name, thanks.order_no, thanks.change_ore))
    if (clearBasket) { basket = []; discounts = []; dine = 'takeaway'; currentCat = visibleCats[0]?.id ?? null }
    receiptScreen(api, m, saleId, who.member_name ?? '', settings, () => draw(), token)
  }

  function cardBox(box: HTMLElement, sale: CreatedSale, changed: boolean, resumeAttempt?: string, clearBasket = true, toPayLabel?: string) {
    if (clearBasket) {
      paying = { method: 'card', to_pay_ore: sale.total_ore, gifts: paying?.gifts ?? [], given_ore: null }
      show()
    }
    cardPayment({
      api, token, sale, box, resumeAttempt, toPayLabel,
      paid: () => {
        openCards = openCards.filter((a) => a.sale_id !== sale.sale_id)
        paidDone(sale.sale_id, clearBasket, { order_no: sale.order_no, change_ore: null })
      },
      payCash: () => cashBox(box, sale, changed, clearBasket, toPayLabel),
      orderCancelled: () => { openCards = openCards.filter((a) => a.sale_id !== sale.sale_id); closeModal(); draw() },
      close: () => { closeModal(); draw() },
      expired: (e) => { closeModal(); toPin(e.message) },
    })
    if (changed) box.insertAdjacentHTML('afterbegin', '<div class="msg error">The menu changed since the order was started; this is the correct total.</div>')
  }

  /** A card payment started earlier whose result this till never saw. The basket is left alone. */
  function resumeCard(a: OpenCardAttempt) {
    const box = openModal('')
    cardBox(box, { sale_id: a.sale_id, order_no: a.order_no, total_ore: a.amount_ore, vat_ore: 0 }, false, a.id, false)
  }

  function cashBox(box: HTMLElement, sale: CreatedSale, changed: boolean, clearBasket = true, toPayLabel = 'To pay') {
    const total = sale.total_ore
    if (clearBasket) {
      paying = { method: 'cash', to_pay_ore: total, gifts: paying?.gifts ?? [], given_ore: null }
      show()
    }
    const quick = [...new Set([total, ...[5000, 10000, 20000, 50000, 100000].filter((v) => v > total)].slice(0, 5))]
    box.innerHTML = `
      <div class="muted">Order #${sale.order_no}${clearBasket ? ` · ${dine === 'eat_in' ? 'Eat in' : 'Takeaway'}` : ''}</div>
      <h2>Cash</h2>
      ${changed ? '<div class="msg error">The menu changed since the order was started; this is the correct total.</div>' : ''}
      <div class="total-row big"><span>${esc(toPayLabel)}</span><span>${formatKr(total)}</span></div>
      <label for="given">Cash given (kr)</label>
      <input id="given" inputmode="decimal" autocomplete="off" placeholder="${(total / 100).toFixed(2).replace('.', ',')}" />
      <div class="chips" style="margin-top:10px">
        ${quick.map((v) => `<button type="button" class="chip" data-q="${v}">${v === total ? 'Exact' : formatKr(v)}</button>`).join('')}
      </div>
      <div class="total-row"><span>Change</span><span id="change">—</span></div>
      <button class="primary" id="pay" disabled>Confirm payment</button>
      <button class="link" id="cancel" style="width:100%">Cancel order payment</button>
      <div class="msg hidden" role="alert"></div>`
    const input = box.querySelector<HTMLInputElement>('#given')!
    const payBtn = box.querySelector<HTMLButtonElement>('#pay')!
    const msg = box.querySelector('.msg.hidden')
    const update = () => {
      const given = parseKr(input.value)
      const ok = given !== null && given >= total
      box.querySelector('#change')!.textContent = given === null ? '—' : ok ? formatKr(given - total) : 'Not enough'
      payBtn.disabled = !ok
      if (clearBasket && paying) { paying.given_ore = given; show() }
    }
    input.addEventListener('input', update)
    input.addEventListener('keydown', (ev) => { if (ev.key === 'Enter' && !payBtn.disabled) payBtn.click() })
    box.querySelectorAll<HTMLButtonElement>('[data-q]').forEach((b) =>
      b.addEventListener('click', () => { input.value = (Number(b.dataset.q) / 100).toFixed(2).replace('.', ','); update() }))
    box.querySelector('#cancel')!.addEventListener('click', async () => {
      // The unpaid order is recorded as cancelled (never deleted), so the basket stays for another try.
      try { await api.cancelSale(token, sale.sale_id) } catch (e) { return handleError(e, msg) }
      openCards = openCards.filter((a) => a.sale_id !== sale.sale_id)
      closeModal(); draw()
    })
    payBtn.addEventListener('click', async () => {
      const given = parseKr(input.value)
      if (given === null || given < total) { showMessage(msg, 'The cash given is less than the total.'); return }
      payBtn.disabled = true; payBtn.textContent = 'Please wait…'
      try {
        await api.payCash(token, sale.sale_id, given)
      } catch (e) {
        payBtn.disabled = false; payBtn.textContent = 'Confirm payment'
        return handleError(e, msg)
      }
      openCards = openCards.filter((a) => a.sale_id !== sale.sale_id)
      paidDone(sale.sale_id, clearBasket, { order_no: sale.order_no, change_ore: given - total })
    })
    input.focus()
  }

  // ---------------- Gift cards ----------------
  const GIFT_SAYS: Record<GiftReason, string> = {
    not_paid: 'That gift card\'s order has not been paid yet.', expired: 'That gift card has expired.',
    off: 'That gift card is switched off.', empty: 'That gift card has no money left.',
    unknown: 'That gift card code is not known.', already_used: 'That gift card is already on this order.',
  }
  const codeBox = (label = 'Gift card code') => `
      <label for="gcode">${label}</label>
      <input id="gcode" autocomplete="off" autocapitalize="characters" placeholder="HGC-XXXX-XXXX" maxlength="30" />`
  /** Today (business day) and 10 years on, as YYYY-MM-DD. */
  const dayRange = () => {
    const t = businessDay(Date.now())
    return { today: t, max: String(Number(t.slice(0, 4)) + 10) + t.slice(4), start: new Date(Number(t.slice(0, 4)), Number(t.slice(5, 7)) - 1, Number(t.slice(8, 10))) }
  }

  /** Selling a gift card: its value and how long it is valid (3 years unless changed). */
  function giftSellForm() {
    const { today, max, start } = dayRange()
    const box = openModal(`
      <h2>Sell a gift card</h2>
      <label for="gvalue">Value (kr)</label>
      <input id="gvalue" inputmode="decimal" autocomplete="off" placeholder="200,00" />
      <label for="guntil">Valid until</label>
      <input id="guntil" type="date" min="${today}" max="${max}" value="${defaultValidUntil(start)}" />
      <button class="primary" id="gadd">Add to order</button>
      <div class="msg hidden" role="alert"></div>
      <button class="link" id="cancel" style="width:100%">Cancel</button>`)
    const msg = box.querySelector('.msg.hidden')
    const value = box.querySelector<HTMLInputElement>('#gvalue')!
    box.querySelector('#cancel')!.addEventListener('click', closeModal)
    value.addEventListener('keydown', (ev) => { if (ev.key === 'Enter') box.querySelector<HTMLButtonElement>('#gadd')!.click() })
    box.querySelector('#gadd')!.addEventListener('click', () => {
      const ore = parseKr(value.value)
      const until = box.querySelector<HTMLInputElement>('#guntil')!.value
      if (ore === null || ore < 100 || ore > 1_000_000) return showMessage(msg, 'A gift card value must be between 1 and 10.000 kr.')
      if (!/^\d{4}-\d{2}-\d{2}$/.test(until) || until < today || until > max) return showMessage(msg, 'Choose a valid-until date from today up to 10 years ahead.')
      if (giftLines() >= GIFT_MAX) return showMessage(msg, 'At most 5 gift cards on one order.')
      add({ item_id: '', extras: [], remove: [], choices: [], giftcard: { value_ore: ore, valid_until: until } })
    })
    value.focus()
  }

  /** What is on a gift card, and until when. */
  function giftCheckForm() {
    const box = openModal(`
      <h2>Check a gift card</h2>
      ${codeBox()}
      <button class="primary" id="gcheck">Check</button>
      <div class="msg hidden" role="alert"></div>
      <button class="link" id="gclose" style="width:100%">Close</button>`)
    const msg = box.querySelector('.msg.hidden')
    const input = box.querySelector<HTMLInputElement>('#gcode')!
    const go = box.querySelector<HTMLButtonElement>('#gcheck')!
    scanButton(input, 'HGC')
    input.addEventListener('scanned', () => go.click())
    input.addEventListener('keydown', (ev) => { if (ev.key === 'Enter') go.click() })
    box.querySelector('#gclose')!.addEventListener('click', closeModal)
    go.addEventListener('click', async () => {
      box.querySelector('.gift-check')?.remove()
      if (!input.value.trim()) return showMessage(msg, 'Type or scan the gift card code.')
      go.disabled = true
      try {
        const r = await api.checkGiftCard(token, input.value)
        go.disabled = false
        if (!r.ok) return showMessage(msg, GIFT_SAYS[r.reason] ?? 'That gift card can\'t be used.')
        msg!.className = 'msg hidden'
        go.insertAdjacentHTML('afterend', `<div class="gift-check msg ok">
          <div><b>${esc(giftCardLabel(r.last4))}</b> <b>${formatKr(r.balance_ore)}</b></div>
          <div>Valid until ${esc(danishDate(r.valid_until))}</div></div>`)
      } catch (e) { go.disabled = false; handleError(e, msg) }
    })
    input.focus()
  }

  /** Paying with gift cards (up to 5); what is left can be paid in cash or by card, or the order cancelled. */
  function giftPayBox(box: HTMLElement, sale: CreatedSale, changed: boolean) {
    let due = sale.total_ore
    let uses = 0
    let status = ''
    const restButtons = () => `
      <button class="primary" id="gcash">Cash for the rest</button>
      ${cardReady() ? '<button class="secondary" id="gcard" style="width:100%;margin-top:10px">Card for the rest</button>' : ''}`
    function render(mode: 'code' | 'choices') {
      box.innerHTML = `
        <div class="muted">Order #${sale.order_no} · ${dine === 'eat_in' ? 'Eat in' : 'Takeaway'}</div>
        <h2>Gift card</h2>
        ${changed ? '<div class="msg error">The menu changed since the order was started; this is the correct total.</div>' : ''}
        ${status ? `<div class="gift-status msg ok">${esc(status)}</div>` : `<div class="total-row big"><span>To pay</span><span>${formatKr(due)}</span></div>`}
        ${mode === 'code' ? `${codeBox()}<button class="primary" id="guse">Use gift card</button>` : ''}
        ${mode === 'choices' && uses < GIFT_MAX ? '<button class="secondary" id="ganother" style="width:100%;margin-top:10px">Another gift card</button>' : ''}
        ${uses ? restButtons() : ''}
        <div class="msg hidden" role="alert"></div>
        <button class="link" id="gcancel" style="width:100%">Cancel order</button>`
      const msg = box.querySelector('.msg.hidden')
      box.querySelector('#ganother')?.addEventListener('click', () => render('code'))
      box.querySelector('#gcash')?.addEventListener('click', () => cashBox(box, { ...sale, total_ore: due }, false, true, 'Still to pay'))
      box.querySelector('#gcard')?.addEventListener('click', () => cardBox(box, { ...sale, total_ore: due }, false, undefined, true, 'Still to pay'))
      box.querySelector('#gcancel')!.addEventListener('click', async () => {
        // Cancelling puts what was taken from the gift cards back on them; the basket stays for another try.
        try { await api.cancelSale(token, sale.sale_id) } catch (e) { return handleError(e, msg) }
        closeModal(); draw()
      })
      const input = box.querySelector<HTMLInputElement>('#gcode')
      const go = box.querySelector<HTMLButtonElement>('#guse')
      if (!input || !go) return
      scanButton(input, 'HGC')
      input.addEventListener('scanned', () => go.click())
      input.addEventListener('keydown', (ev) => { if (ev.key === 'Enter') go.click() })
      go.addEventListener('click', async () => {
        if (!input.value.trim()) return showMessage(msg, 'Type or scan the gift card code.')
        go.disabled = true
        try {
          const r = await api.payGiftCard(token, sale.sale_id, input.value)
          go.disabled = false
          if (!r.ok) return showMessage(msg, GIFT_SAYS[r.reason] ?? 'That gift card can\'t be used.')
          if (r.paid) return paidDone(sale.sale_id, true, { order_no: sale.order_no, change_ore: null })
          uses++
          due = r.still_to_pay_ore
          if (paying) { paying.gifts.push({ last4: r.last4, amount_ore: r.used_ore }); paying.to_pay_ore = due; show() }
          status = `Used ${formatKr(r.used_ore)} · Left on card ${formatKr(r.balance_ore)} · Still to pay ${formatKr(due)}`
          render('choices')
        } catch (e) { go.disabled = false; handleError(e, msg) }
      })
      input.focus()
    }
    render('code')
  }

  // ---------------- Modal helpers ----------------
  function openModal(html: string): HTMLElement {
    closeModal()
    document.body.insertAdjacentHTML('beforeend', `<div class="modal-bg" id="modal"><div class="modal card">${html}</div></div>`)
    return document.querySelector<HTMLElement>('#modal .modal')!
  }
  function closeModal() { document.getElementById('modal')?.remove() }

  // ---------------- Customer screen ----------------
  function show() {
    link.send(buildView({ shop: m.store_name, footer: settings.receipt_footer, basket, menu,
      discounts: discounts.map((d) => ({ name: d.name, lineKey: d.lineKey })), priced: lastCalc, pay: paying, guest }))
  }
  function welcome() { paying = null; link.send(welcomeView(m.store_name, settings?.receipt_footer ?? null, guest)) }
  /** Leaving the till for the code screen: the customer sees Welcome. */
  function toPin(notice?: string) { welcome(); nav.toPin(notice) }

  draw()
}
