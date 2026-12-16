# Dark Till Layout and Customer Display Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give the till the owner's dark layout in brand colours, and add a customer screen in a second window on the same Mac that shows the order live.

**Architecture:**
- A pure function turns the till's basket, discounts, totals and payment state into a snapshot of what the customer may see.
- The till posts each snapshot on a `BroadcastChannel`. A second window of the same app (`index.html?customer=1`) renders the snapshots and never talks to the database.
- The till layout is a markup and CSS change to the sell screen only, with every dark style scoped under `body:has(.sell)`.

**Tech Stack:** Vite + vanilla TypeScript, Vitest (Node 22: `BroadcastChannel` is global), Playwright e2e against the mocked backend in the scratchpad (`e2e.cjs`).

**Spec:** `docs/superpowers/specs/2026-12-16-till-layout-customer-display-design.md`

## Global Constraints

- **No database change.** No new server functions and no new API calls.
- **Colours:** only the brand variables in `src/style.css`: `--cobalt #0047ab`, `--cobalt-dark #00337a`, `--snow #fffafa`, `--lime #b0ff1a`, `--lime-dark #8fd400`, `--ink #0b1a33`. Lighter or darker shades of these are allowed.
- **Dark styles stay on the till:** every new dark style is scoped under `body:has(.sell)` (the till and its pop-ups) or `.cust` (the customer window). The receipt, back office, kitchen, sign-in and code screens must look exactly as they do today.
- **Keep the till's ids and classes:** keep every id and class the e2e scenarios use, including `#total`, `.item-btn`, `[data-item]`, `.cat-tab`, `[data-cat]`, `[data-dine]`, `#cash`, `#card`, `#giftpay`, `#giftcard`, `#checkgift`, `#discount`, `#orders`, `#eod`, `#switch`, `#clear`, `.bline`, `[data-inc]`, `[data-dec]`, `[data-ldisc]`, `[data-undisc]`, `.disc-row`, `.seg`, `#modal`.
- **Till behaviour unchanged:** every rule, message, confirm and disabled state on the till stays as it is today.
- **Customer screen privacy:** it never shows a staff name, staff code, session token, full gift card or voucher code, or manager details. Gift cards paid with show as `giftCardLabel(last4)` → `Gift card ••••1234`.
- **Customer screen wording (exact):**
  - `Velkommen · Welcome`
  - `I alt · Total`
  - `incl. moms`
  - `At betale · To pay`
  - `Mangler · Still to pay`
  - `Betalt · Paid`
  - `Byttepenge · Change`
  - `Betal på kortterminalen · Please pay on the card reader`
  - `Tak! · Thank you!`
  - `Ordre · Order #<n>`
- **Thank-you screen:** shown for 10 000 ms, then Welcome. A new order replaces it at once; a Welcome message does not.
- **Channel name:** `harmony-customer-display`. Customer window URL: the app URL with `?customer=1`. Window name: `harmony-customer`.
- **Money format:** always `formatKr` from `src/money.ts`.

## Review Focus

1. **Cashier closes the receipt within 10 s.** The till sends Welcome, and the customer must still see Thank you until the 10 s are up (Task 3: `visibleView` test).
2. **Customer window opened or reloaded mid-order.** It must show the current order at once, not Welcome (Task 3: hello/answer test).
3. **A discount the till takes off automatically** ("nothing left to discount"). The customer total must equal the till total after removal, because the view is built from the same calc `draw()` used (Task 4 e2e: compare totals).
4. **"Cancel order payment" on cash, card or gift card.** The customer screen goes back from "To pay" to the order (Task 4 e2e).
5. **A long order (25 lines).** The newest line stays visible on the customer screen (Task 4 e2e: last line in view).

---

### Task 1: The dark till layout

**Files:**
- Modify: `src/screens/sell.ts` (the `draw()` markup, category tabs, scroll handling)
- Modify: `src/style.css`
- Create: `src/menuSections.ts`
- Test: `tests/menuSections.test.ts`; e2e `scratchpad/t-layout.cjs` (new); all 12 existing scenarios

**Interfaces:**
- Produces:
  - `menuSections(items: MenuItem[], cats: { id: string; name: string }[]): { cat_id: string; name: string; shade: number; items: MenuItem[] }[]`, in category order. Items stay in their given order, and categories without items are left out. `shade` is the section's index modulo 5 and picks the tile style `.shade-0` … `.shade-4`, where `.shade-4` is the lime-outline style.
  - A `#custscreen` button in the order panel. It does nothing until Task 4.

- [ ] **Step 1: Write the failing test** `tests/menuSections.test.ts`

```ts
it('groups items under their category, in category order, skipping empty ones', () => {
  const cats = [{ id: 'b', name: 'Burgers' }, { id: 'x', name: 'Empty' }, { id: 'd', name: 'Drinks' }]
  const items = [{ id: 'cola', category_id: 'd' }, { id: 'buff', category_id: 'b' }, { id: 'dbl', category_id: 'b' }] as MenuItem[]
  const s = menuSections(items, cats)
  expect(s.map((x) => x.cat_id)).toEqual(['b', 'd'])
  expect(s[0].items.map((i) => i.id)).toEqual(['buff', 'dbl'])
  expect(s.map((x) => x.shade)).toEqual([0, 1])
})
it('cycles five shades', () => {
  const cats = Array.from({ length: 7 }, (_, i) => ({ id: 'c' + i, name: 'C' + i }))
  const items = cats.map((c) => ({ id: c.id + 'i', category_id: c.id })) as MenuItem[]
  expect(menuSections(items, cats).map((x) => x.shade)).toEqual([0, 1, 2, 3, 4, 0, 1])
})
```

- [ ] **Step 2: Run `npx vitest run tests/menuSections.test.ts`.** Expected: FAIL (module not found).

- [ ] **Step 3: Implement `menuSections` in `src/menuSections.ts`.** Run the test. Expected: PASS.

- [ ] **Step 4: Write the failing e2e scenario `t-layout.cjs`.** Use the menu from `t-sell.cjs` (Burgers, Sides, Meals). It asserts:
  - `.order-panel` comes before `.menu-panel` in the DOM, and its bounding box is on the left.
  - Every category has a section `#sec-<cat id>` with an `h3` holding its name.
  - All items are present on the page at once: `[data-item=burger]` and `[data-item=fries]` without clicking a tab.
  - Clicking `.cat-tab[data-cat=cm]` brings `#sec-cm`'s top within 80 px of `.menu-panel`'s top, and that tab gets class `on`.
  - Scrolling `.menu-panel` back to the top makes `[data-cat=cb]` `on` again.
  - `[data-item=shake]` is disabled and shows `Sold out`.
  - In the order panel these appear in this order: `.seg`, `.basket-lines`, `#giftcard`, `#discount`, `.total-bar` (holding `#total`), `#cash`, `#orders`, `#custscreen`.
  - `getComputedStyle(document.body).backgroundColor` is not white on the till, and is white again on the receipt screen after a cash sale.

  Run it. Expected: FAIL.

- [ ] **Step 5: Rebuild the till markup in `draw()`.**
  - `<div class="sell">` holds `<aside class="order-panel">` first, then `<section class="menu-panel">`.
  - The menu shows `menuSections(...)` as `<section id="sec-<id>"><h3>name</h3><div class="item-grid">tiles with class shade-N</div></section>`.
  - Clicking a tab calls `scrollIntoView` on its section. It no longer filters items, so drop `currentCat` filtering but keep the variable for the highlighted tab.
  - A `scroll` listener on `.menu-panel` marks `on` the last section whose top is at or above the panel's top + 80 px. The listener updates class names only and doesn't call `draw()`.
  - Order panel content, top to bottom:
    1. `.who`: the staff name, then `·`, then the time as `dd.mm.yyyy HH:MM`.
    2. `.seg` (Eat in / Takeaway).
    3. The open-card notices.
    4. `.basket-lines`.
    5. Discount rows, `.gift-row`, then `#discount`.
    6. `.total-bar`: `Total` and `#total`, with moms under them.
    7. The messages.
    8. `.pay-row`: `#cash`, `#card`, `#giftpay`.
    9. The card-reader hint.
    10. `.till-links`: `#orders`, `#eod`, `#switch`, `#clear`, `#custscreen`.
  - Every handler stays as it is.

- [ ] **Step 6: Restyle under `body:has(.sell)` in `style.css`.**
  - Ink background. The order panel is one step lighter, with snow text.
  - `.total-bar` is lime with ink text.
  - `.menu-panel` is its own scroll area: height `calc(100vh - <bar height>)`.
  - Tiles: `.shade-0..3` are cobalt shades; `.shade-4` is ink with a lime border and lime price.
  - Sold out stays greyed.
  - `.modal` is dark, with inputs that stay readable.
  - `.msg.error` and `.msg.ok` are readable on dark.
  - At `max-width: 860px` the panels stack.

  Run `t-layout.cjs`, then all 12 scenarios. Expected: all PASS. If a scenario breaks only because a button moved, change only its selector and ledger it as a Ruling.

- [ ] **Step 7: Commit.** Message: "Till: dark layout in brand colours, menu on one page". Run `npx tsc --noEmit` and `npx vitest run` first. Expected: clean, all pass.

### Task 2: What the customer may see

**Files:**
- Create: `src/display.ts`
- Test: `tests/display.test.ts`

**Interfaces:**
- Consumes: `BasketLine`, `describeLine`, `lineUnitOre`, `isGiftLine` from `src/basket.ts`; `giftCardLabel` from `src/giftcard.ts`; `Menu` from `src/api.ts`.
- Produces:

```ts
export interface PayState { method: 'cash' | 'card' | 'giftcard'; to_pay_ore: number; gifts: { last4: string; amount_ore: number }[]; given_ore: number | null }
export interface TillState {
  shop: string; footer: string | null; basket: BasketLine[]; menu: Menu
  discounts: { name: string; lineKey?: string }[]          // same order as priced.amounts
  priced: { amounts: number[]; total_ore: number; vat_ore: number }
  pay: PayState | null
}
export interface DisplayDiscount { name: string; amount_ore: number }
export interface DisplayLine { qty: number; title: string; details: string[]; amount_ore: number; discounts: DisplayDiscount[] }
export type DisplayView =
  | { state: 'welcome'; shop: string; footer: string }
  | { state: 'order'; shop: string; lines: DisplayLine[]; discounts: DisplayDiscount[]; total_ore: number; vat_ore: number }
  | { state: 'paying'; shop: string; method: PayState['method']; total_ore: number; gifts: DisplayDiscount[];
      to_pay_ore: number; given_ore: number | null; change_ore: number | null }
  | { state: 'thanks'; shop: string; order_no: number; change_ore: number | null }
export function buildView(s: TillState): DisplayView
export function welcomeView(shop: string, footer: string | null): DisplayView
export function thanksView(shop: string, order_no: number, change_ore: number | null): DisplayView
```

Rules:
- **No payment and an empty basket:** Welcome. `footer` becomes `''` when it is null.
- **No payment and items in the basket:** Order.
  - Each line has `amount_ore = lineUnitOre × qty` and the title and details from `describeLine`.
  - A discount with a `lineKey` sits under its line. The rest go in `discounts`.
  - Discount amounts come from `priced.amounts[i]`.
  - `total_ore` and `vat_ore` come from `priced`.
- **A payment in progress:** Paying.
  - `total_ore` comes from `priced`, `to_pay_ore` from `pay`, and the gifts are `{ name: giftCardLabel(last4), amount_ore }`.
  - `change_ore = given_ore - to_pay_ore` when `given_ore ≥ to_pay_ore`, otherwise null.
- The view is always built field by field. Never spread the input.

- [ ] **Step 1: Write the failing tests in `tests/display.test.ts`.** Use a tiny menu (burger 8500, cheese extra 1000, cola 3000).
  - `welcome when the basket is empty` → `{ state: 'welcome', shop: 'KTM Smash Burger', footer: '' }`.
  - `order lines with extras and line and order discounts`: basket 2× burger + cheese (key k1), 1× cola (k2); discounts `[{ name: 'Staff 20%', lineKey: 'k1' }, { name: 'Voucher', lineKey: undefined }]`; priced `{ amounts: [3800, 1000], total_ore: 17200, vat_ore: 3440 }`. Expect lines `[{ qty: 2, title: 'Burger', details: ['+ Cheese'], amount_ore: 19000, discounts: [{ name: 'Staff 20%', amount_ore: 3800 }] }, { qty: 1, title: 'Cola', details: [], amount_ore: 3000, discounts: [] }]`, `discounts: [{ name: 'Voucher', amount_ore: 1000 }]`, `total_ore: 17200`, `vat_ore: 3440`.
  - `a gift card being bought shows as Gift card with its value`: title `Gift card`, amount 50000.
  - `paying after a gift card shows what is still to pay`: pay `{ method: 'giftcard', to_pay_ore: 5600, gifts: [{ last4: '7KQ2', amount_ore: 8000 }], given_ore: null }` → `gifts: [{ name: 'Gift card ••••7KQ2', amount_ore: 8000 }]`, `to_pay_ore: 5600`, `change_ore: null`.
  - `cash change`: given 20000, to pay 13600 → `change_ore: 6400`. Given 10000 → `change_ore: null`.
  - `never passes on anything else`: call `buildView({ ...state, staff: 'Pashi Sherpa', token: 'tok-123' } as any)` and also with a gift line. `JSON.stringify(view)` must not contain `Pashi`, `tok-123` or `HGC-`.
  - `thanksView` → `{ state: 'thanks', shop, order_no: 12, change_ore: 6400 }`.

- [ ] **Step 2: Run `npx vitest run tests/display.test.ts`.** Expected: FAIL (module not found).

- [ ] **Step 3: Implement `src/display.ts`.** Run the tests. Expected: PASS.

- [ ] **Step 4: Commit.** Message: "Customer display: what the customer may see". Expected: tsc clean, vitest all pass.

### Task 3: The customer window and the link between windows

**Files:**
- Create: `src/displayLink.ts`, `src/screens/customer.ts`
- Modify: `src/main.ts` (start the customer screen when `?customer=1`, before `createApi`), `src/style.css` (`.cust` styles)
- Test: `tests/displayLink.test.ts`, `tests/customer.test.ts`

**Interfaces:**
- Consumes: `DisplayView`, `welcomeView` (Task 2).
- Produces:
  - `export const CHANNEL = 'harmony-customer-display'`
  - `export function tillLink(): { send(v: DisplayView): void }`: one shared channel per page. It remembers the last view and answers `{ type: 'hello' }` with `{ type: 'view', view: last }`.
  - `export function customerLink(onView: (v: DisplayView) => void): { close(): void }`: posts `{ type: 'hello' }` once when created, and calls `onView` for every `{ type: 'view' }`.
  - `export function visibleView(latest: DisplayView, thanks: DisplayView | null, thanksAt: number, now: number): DisplayView`: shows `thanks` while `now - thanksAt < 10000` and `latest` is welcome; otherwise shows `latest`.
  - `export function customerHtml(v: DisplayView): string` in `src/screens/customer.ts` (escaped with `esc`).
  - `export function customerScreen(): void` in `src/screens/customer.ts`.
  - `export function openCustomerWindow(): void` in `src/displayLink.ts`: `window.open(location.pathname + '?customer=1', 'harmony-customer', 'popup,width=1024,height=768')`.

- [ ] **Step 1: Write the failing tests.**
  - `tests/displayLink.test.ts`:
    - `a customer window opened late gets the current view`:
      1. `tillLink().send(orderView)`.
      2. Then create `customerLink(spy)`.
      3. Await a tick (`await new Promise((r) => setTimeout(r, 20))`).
      4. Expect `spy` called with `orderView`.
    - `every send reaches the customer`: send welcome, then order. The spy's last call is the order.
    - `visibleView` keeps thanks over welcome for 10 s: at `thanksAt + 9999` it is thanks; at `+10000` it is welcome.
    - `visibleView` lets a new order replace thanks at once.
    - Close every channel in `afterEach`.
  - `tests/customer.test.ts`:
    - `customerHtml(welcome)` contains `Velkommen · Welcome` and the shop name.
    - `customerHtml(order)` contains each title, `I alt · Total` and `formatKr(total)`.
    - `customerHtml(paying with gifts)` contains `Gift card ••••7KQ2` and `Mangler · Still to pay`.
    - `customerHtml(paying cash with change)` contains `Byttepenge · Change` and `64,00 kr.`.
    - `customerHtml(paying card)` contains `Betal på kortterminalen · Please pay on the card reader`.
    - `customerHtml(thanks)` contains `Tak! · Thank you!` and `Ordre · Order #12`.
    - A shop name `<b>x</b>` comes out escaped.

- [ ] **Step 2: Run `npx vitest run tests/displayLink.test.ts tests/customer.test.ts`.** Expected: FAIL (modules not found).

- [ ] **Step 3: Implement both modules.**
  - `customerScreen()`:
    - Adds class `cust` to `body` and hides the `.bar`.
    - Sets `document.title = 'Harmony – customer screen'`.
    - Renders `welcomeView('Harmony', null)` plus a small hint: `Drag this window to the customer screen and press ⌃⌘F for full screen`. The hint shows only until the first view arrives.
    - Keeps `latest`, `thanks` and `thanksAt`, and re-renders on each view and on a 1 s interval using `visibleView`.
    - After each render, scrolls `.cust-lines` to the bottom.
  - In `main.ts`, check `new URLSearchParams(location.search).get('customer') === '1'` first. If it is set, call `customerScreen()` and return, without signing in.
  - `.cust` styles: full-window cobalt (Welcome and Thank you) or ink (Order and Paying), snow text, lime accents, 28–40 px lines, a 64 px+ total.

  Run the tests. Expected: PASS.

- [ ] **Step 4: Commit.** Message: "Customer display: the customer window". Expected: tsc clean, vitest all pass.

### Task 4: The till drives the customer screen

**Files:**
- Modify: `src/screens/sell.ts`
- Test: e2e `scratchpad/t-display.cjs` (new); all scenarios

**Interfaces:**
- Consumes: `buildView`, `welcomeView`, `thanksView`, `PayState` (Task 2); `tillLink`, `openCustomerWindow` (Task 3).

The till holds `let pay: PayState | null = null` and a `show()` that calls `tillLink().send(buildView({...}))` using the calc `draw()` just computed. The hooks:
- **`draw()`:** ends with `show()`. Before that, it clears `pay` whenever no payment window is open, which `draw()` can tell because it is only called with the modal closed.
- **`pay(kind)`, once the sale is created:** sets `pay = { method: kind, to_pay_ore: sale.total_ore, gifts: [], given_ore: null }`, then `show()`.
- **`cashBox` `update()`:** sets `pay.given_ore` from the parsed input (null when it isn't a number) and `pay.to_pay_ore = total`, then `show()`.
- **`giftPayBox`, after a successful use:** pushes `{ last4: r.last4, amount_ore: r.used_ore }` and sets `to_pay_ore = r.still_to_pay_ore`, then `show()`.
- **"Cash for the rest" and "Card for the rest":** set `pay.method`, then `show()`.
- **`cardBox`:** sets `pay.method = 'card'`, then `show()`.
- **`paidDone(saleId, clearBasket, thanks?: { order_no: number; change_ore: number | null })`:**
  - When `clearBasket` and `thanks` are both given, send `thanksView(shop, …)` instead of `show()`.
  - Cash passes `{ order_no, change_ore: given - total }`, card passes `{ order_no, change_ore: null }`, and a gift card that pays the lot passes `null` change.
- **Every cancel and close of a payment window:** goes through `closeModal(); draw()`, which shows the order again.
- **`#orders`, `#eod`, `#switch`:** send `welcomeView(shop, footer)` before leaving.
- **`#custscreen`:** calls `openCustomerWindow()`.

Here `shop` is `m.store_name` and `footer` is `settings.receipt_footer`.

- [ ] **Step 1: Write the failing e2e scenario `t-display.cjs`** (the `t-sell.cjs` menu plus one 'Staff 20%' order preset and one gift card in the mock). Steps:
  1. Sign in. `const [cust] = await Promise.all([page.waitForEvent('popup'), page.click('#custscreen')])`, then wait for `.cust`. It shows `Velkommen · Welcome` and `Harmony Burger`, and no staff name `Cass`.
  2. Add a burger with cheese. The customer screen shows `Classic Burger`, `+ Cheese` and the till's `#total` text.
  3. Add the order discount. The customer shows `Staff 20%`, and its total equals the till `#total`.
  4. Open Cash. The customer shows `At betale · To pay`. Type 200,00. The customer shows `Byttepenge · Change` with the right change.
  5. Click `#cancel`. The customer is back to the order (shows `Classic Burger`, no `At betale`).
  6. Pay with a gift card that covers part of it. The customer shows `Gift card ••••` and `Mangler · Still to pay`.
  7. Take cash for the rest and confirm. The customer shows `Tak! · Thank you!` and `Ordre · Order #`.
  8. Close the receipt at once. The customer still shows Thank you.
  9. Run `await cust.clock` or wait about 10.5 s. The customer shows Welcome.
  10. Add 25 items. The last `.cust-line` is inside the visible box of `.cust-lines`.
  11. Close the customer window and add an item on the till. No error appears, and `#total` updates.
  12. Click `#custscreen` again with items in the basket. The new window shows the items at once.
  13. Click `#orders`. The customer shows Welcome.
  14. Make sure no `.cust` page text ever contains `Cass` or `HGC-`.

  Run it. Expected: FAIL (no `#custscreen` action yet).

- [ ] **Step 2: Wire the hooks listed above into `sell.ts`.** Run `t-display.cjs`. Expected: PASS.

- [ ] **Step 3: Run all scenarios, `npx vitest run` and `npx tsc --noEmit`.** Expected: 14 scenarios PASS, vitest all pass, tsc clean.

- [ ] **Step 4: Commit.** Message: "Till drives the customer screen".

### Task 5: Go-live

- [ ] **Step 1: Take the screenshots** (deviceScaleFactor 2) into the scratchpad: the till with an order, a pop-up on the till, and each customer state (welcome, order, paying cash with change, gift card still to pay, thanks). Look at each one. Fix anything hard to read before sending.
- [ ] **Step 2: Run the full checks.**
  - `PGHOST=/tmp/harmony-pg bash supabase/tests/run.sh`. Expected: 11 PASS. Nothing in the database changed; this is a regression check.
  - vitest, tsc, and all e2e scenarios.
- [ ] **Step 3: Do the final review, push the branch, and fast-forward `main` once the owner has seen the pictures.**
  - No database step.
  - Mac test steps for the owner: `git pull`, `npm run dev`, click Customer screen, drag the window to the second monitor, press ⌃⌘F.
