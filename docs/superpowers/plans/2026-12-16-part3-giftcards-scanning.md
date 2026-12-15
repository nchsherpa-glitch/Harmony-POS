# Part 3 — Gift cards and camera scanning: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Customers buy gift cards at the till (no moms at sale) and pay with one or more of them later; the database keeps every card's balance in a frozen ledger, refunds go back onto the cards first, the Z/X report keeps gift cards apart from food, managers look cards up in the back office, and any code box can be filled by scanning a QR code with the device's camera.

**Architecture:** A gift card is sold as a `sale_lines` row of type `giftcard` created by `create_sale`; its card row (`gift_cards`) exists from then on but only gets money (an `issue` move) when its sale is paid. Balance = sum of `gift_card_moves`, read under a row lock. Paying with a card is a `giftcard` payment on a still-pending order; cash and card then charge only what is still to pay, and the order is paid when nothing is left. Two triggers on `sales` keep the ledger right whatever path finishes an order (paid → issue; cancelled → give redeemed amounts back), and one on `kitchen_tickets` skips orders with no food. Scanning is an in-app camera window (getUserMedia + a JS QR decoder) used by every code box.

**Tech Stack:** Postgres (Supabase), pgcrypto, Vite + vanilla TS, Vitest, Playwright e2e (scratchpad mock `e2e.cjs`), npm `qrcode` (already used; QR on printed cards), npm `jsqr` for reading QR codes from camera frames (check its current API with Context7 before use).

**Spec:** `docs/superpowers/specs/2026-12-16-codes-discounts-giftcards-design.md` — section "3. Gift cards and camera scanning", "Builder's calls", "Design notes". Note: custom discounts were removed after Part 2 (migration `…_presets_only.sql`); nothing here brings them back.

## Global Constraints
- Money is integer øre. A gift card's value is 100–1 000 000 øre (1–10 000 kr). Valid-until: a date from today to today + 10 years; the till suggests today + 3 years.
- Gift card codes: `HGC-XXXX-XXXX` from alphabet `23456789ABCDEFGHJKMNPQRSTUVWXYZ`; typed or scanned input is matched after uppercasing, removing spaces and dashes, and dropping a leading `HGC`. Lookup = `private.code_fingerprint(store, 'giftcard:' || 8 chars)`. Full codes live only in `private.gift_card_codes`; `gift_cards` shows `code_last4`.
- Moms is never charged on gift card lines: `vat_ore = round(food_total × rate / (100 + rate))` where food_total = sale total minus gift card lines. Discounts never touch gift card lines (they are not in the discount groups).
- An order holds at most 5 gift card lines and at most 5 gift card payments. A gift card can't be paid with a gift card. Gift cards never give change.
- A card can be used only when its sale is paid, it is `active`, the business day ≤ `valid_until`, and its balance > 0.
- Old sales' hashes must not change (gift card lines and payments use the existing line/payment hash parts; nothing is added for sales without them).
- Same patterns as before: tables select-only for members; writes through `security definer` functions with `search_path=''`; revoke from public/anon; every action in `audit_log`; back office functions check `private.is_store_admin`; till functions take a staff session token.
- Check/pay answers (not raised): `{ok:false, reason}` with reason `unknown | not_paid | expired | off | empty`. Raised texts (exact): `'a gift card can''t be paid with a gift card'`, `'at most 5 gift cards on one order'`, `'at most 5 gift card payments on one order'`, `'a gift card value must be between 1 and 10.000 kr.'`, `'choose a valid-until date from today up to 10 years ahead'`, `'this order is already paid or cancelled'`, `'that gift card has already been used, so it can''t be refunded'`.

## Review Focus
1. **The same card used on two tills at the same moment** → the second gets only what is left (row lock on the card); the balance never goes below 0. (Task 2 test: two `pay_giftcard` on different pending orders with one 100 kr card for 80 kr + 80 kr → 80 then 20.)
2. **An order partly paid by gift card, then cancelled** → the amounts go back on the cards. (Task 2 test.)
3. **Refund of food paid with two cards and cash** → cards first, newest card first, up to what each paid; the rest by the chosen method; never more than was paid. (Task 3 test.)
4. **Refunding a bought gift card that has been spent** → refused; an unspent one → refunded and switched off, balance 0. (Task 3 test.)
5. **A gift card sold together with food and a 10 % discount** → discount only on the food, moms only on the food, card value in full. (Task 1 test: burger 65 kr + card 200 kr + 10 % → total 258,50, vat 11,70.)

---

### Task 1: Gift card records and selling a card (database)

**Files:** Create `supabase/migrations/20261216120000_giftcards.sql`, `supabase/tests/95_giftcards.sql`.

**Interfaces (produces):**
- `alter sale_lines line_type check` to allow `'giftcard'`; `payments.method` check to allow `'giftcard'`.
- `public.gift_cards(id uuid pk, store_id, value_ore int, valid_until date, code_last4 text, sold_sale_id uuid → sales, sold_line_no int, active bool default true, created_at)`; RLS select for members.
- `private.gift_card_codes(card_id pk → gift_cards, store_id, code text, lookup text, unique(store_id, lookup))`; no grants.
- `public.gift_card_moves(id uuid pk, card_id → gift_cards, store_id, sale_id uuid → sales null, amount_ore int (≠0), kind text issue|redeem|refund|cancel|void|extend, created_at)`; frozen (`frozen_guard` triggers, no truncate); RLS select for members. (`extend` rows have amount 0 — allow 0 only for `extend`.)
- `private.gift_card_balance(p_card uuid) returns int` = sum of moves.
- `private.find_gift_card(p_store, p_code) returns public.gift_cards` (null row when unknown); `private.gift_card_problem(c public.gift_cards) returns text` → `not_paid` (no issue move) | `off` | `expired` | `empty` | null.
- `create_sale` (create or replace, same 4 arguments): a `p_lines` element `{"giftcard": {"value_ore": int, "valid_until": "YYYY-MM-DD"}}` makes a top-level line `{line_type 'giftcard', name 'Gift card', qty 1, unit = line total = value, item_id null}` and a `gift_cards` row + code (generated like voucher codes); gift card lines are left out of the discount groups (`v_top` lists only food lines; `line` numbers in `p_discounts` count food items only) and out of the moms base. Return value unchanged.
- Trigger `private.sales_finished()` AFTER UPDATE OF status ON `sales`: pending→paid of a `sale` → insert an `issue` move (+value) for each card with `sold_sale_id = new.id`; pending→cancelled → insert a `cancel` move (+amount) for each `redeem` move of that sale.
- Trigger `private.kitchen_food_only()` BEFORE INSERT ON `kitchen_tickets`: return null when the sale has no line other than `giftcard`.
- `public.check_gift_card(p_token, p_code) returns jsonb` → `{ok:true, card_id, last4, balance_ore, valid_until}` or `{ok:false, reason}`; logs `gift_card_checked`.
- `public.gift_card_codes_for_sale(p_token, p_sale) returns jsonb` → `[{card_id, code, value_ore, valid_until}]` for cards sold in that sale; only while the sale is paid and finished less than 15 minutes ago (reprints after that show `code_last4` only — ruling: stops a reprint from leaking a spendable code); logs `gift_card_code_shown`.
- Back office (admin): `public.find_gift_card_admin(p_store, p_code) returns jsonb` → `{card_id, last4, value_ore, balance_ore, valid_until, active, moves:[{kind, amount_ore, sale_id, order_no, created_at}]}` or null; `public.set_gift_card(p_store, p_card, p_active bool, p_valid_until date)` → switches off/on and/or extends (writes an `extend` move of 0 when the date changes); logs `gift_card_changed`.
- [ ] **Step 1:** Write `95_giftcards.sql` (store `95000000-…95`, owner `…95a`, till `…95b`, other owner `…95c`, cashier `'151515'`, manager `'252525'`; reuse `t.v`, `t.unlock`, `t.expect_error`): selling burger 6500 + card 20000 with Student 10 % → total 25850, vat 1170, sale_discounts amount 650, line `discount_ore` on the burger only; code matches `^HGC-[2-9A-HJKMNP-Z]{4}-[2-9A-HJKMNP-Z]{4}$`; `private.gift_card_codes` refused to authenticated; `check_gift_card` before payment → `not_paid`, after `pay_cash` → ok balance 20000; lower-case/no-dash/no-`HGC` input works; unknown → `unknown`; value 50 and 1000001 refused; valid-until yesterday refused; 6 cards refused; a card-only order gets no kitchen ticket, a food order does; cancelled card sale never issues; `gift_card_codes_for_sale` returns the code now and `[]` after moving `finished_at` back 16 min (as superuser with the frozen trigger briefly disabled inside a rolled-back block — or test the 15-minute rule with a helper that takes `now` as a parameter: implementer's call); admin find/switch off/extend work, cashier session and other shop refused; every finished sale still matches its hash.
- [ ] **Step 2:** `PGHOST=/tmp/harmony-pg bash supabase/tests/run.sh` → FAIL 95. **Step 3:** Implement. **Step 4:** all PASS. **Step 5:** Commit `"Gift cards: records, selling a card, balance check"`.

### Task 2: Paying with gift cards (database)

**Files:** Modify the Task 1 migration and test.

**Interfaces:**
- Consumes: Task 1 tables, `find_gift_card`, `gift_card_problem`, `gift_card_balance`.
- Produces: `private.still_to_pay(p_sale uuid) returns int` = `total_ore − Σ payments.amount_ore`.
- `public.pay_giftcard(p_token, p_sale, p_code) returns jsonb` → `{ok:true, used_ore, balance_ore, still_to_pay_ore, paid bool}` or `{ok:false, reason}` (answered). Locks the sale then the card; refuses a sale with a `giftcard` line (raise), a 6th gift card payment (raise), a card already used on this order (`reason 'already_used'`), a card waiting on the reader (same message as `pay_cash`). Takes `min(balance, still_to_pay)`; payment row `method 'giftcard', amount, external_ref = card id`; `redeem` move (−amount, sale). When still_to_pay reaches 0: `finish_sale(…, 'paid')`, kitchen ticket, audit `sale_paid` with method `giftcard`. Logs `gift_card_used`.
- `pay_cash` and `card_start` (create or replace): charge `still_to_pay` instead of `total_ore` (cash: tendered ≥ still to pay, change from that; card: SumUp amount and attempt amount = still to pay). `card_check` needs no change (it uses the attempt amount).
- [ ] **Step 1:** Add tests: 100 kr card + order 80 kr → paid, balance 20; second order 80 kr with the same card → used 20, still 60, not paid; `pay_cash` 6000 → paid, change 0; a third order → `empty`; two cards on one order newest last; cancel a part-paid order → balance back (cancel move); card on an order containing a gift card → raise; same card twice on one order → `already_used`; expired / switched-off card → reason; `pay_cash` with less than still-to-pay refused.
- [ ] **Step 2–4:** RED, implement, GREEN (all files). **Step 5:** Commit `"Pay with gift cards; cash and card charge what is still to pay"`.

### Task 3: Refunds and reports with gift cards (database)

**Files:** Modify the Task 1 migration and test.

**Interfaces:**
- `create_refund` (create or replace, same arguments; `p_method` now means "how the rest goes back"):
  - A `giftcard` line can be refunded only while its card has no `redeem` move (else raise the exact text above); it writes a `void` move of −balance and sets `active = false`. Its value goes back by `p_method`.
  - Food refunded from an order with gift card payments: the refund amount goes back to the cards first — newest gift card payment first, each up to what it paid minus what was already refunded to it — as `giftcard` payments on the refund sale (`external_ref` = card id) plus `refund` moves (+amount); the rest goes back by `p_method` (SumUp only for that rest; skip SumUp when the rest is 0).
  - Refund moms = `round(food part × rate / (100 + rate))`.
- `private.period_report` (create or replace): `sales`, `refunds`, `net_ore`, `dine`, `staff` use the food amount (`total_ore` minus gift card lines); `items` leaves out gift card lines; `methods` adds `giftcard_in_ore` / `giftcard_out_ore`; new `gift_cards: {sold_count, sold_ore, refunded_count, refunded_ore, redeemed_ore, returned_ore}`. Grand totals in `close_day` stay as they are (money taken).
- [ ] **Step 1:** Add tests: order 100 kr paid with card A 30 + card B 50 + cash 20, refund all → B gets 50, A 30, cash 20; partial refund 60 → B 50, A 10; unspent bought card refunded → cash out 200, card balance 0, inactive, `check` → `off`; spent card refund refused; x_report gift_cards section and food-only `sales.total_ore` match; old Z numbers unchanged for a store without gift cards (Part 2 test still passes).
- [ ] **Step 2–4:** RED, implement, GREEN. **Step 5:** Commit `"Refunds go back onto gift cards; reports keep gift cards apart"`.

### Task 4: App — gift card rules and API

**Files:** Modify `src/api.ts`, `src/basket.ts`, `src/discount.ts` (if the groups need it), `src/refund.ts`; create `src/giftcard.ts`; tests `tests/giftcard.test.ts`, `tests/api.test.ts`, `tests/basket.test.ts`, `tests/refund.test.ts`, `tests/reportview.test.ts`.

**Interfaces (produces):**
- `src/giftcard.ts`: `normalizeGiftCode(text): string` (same rule as the database); `defaultValidUntil(today: Date): string` (+3 years, ISO date); `giftCardLabel(last4: string): string` → `'Gift card ••••' + last4`; `GIFT_MAX = 5`.
- `BasketLine` gains an optional `giftcard?: { value_ore: number; valid_until: string }`; `toSalePayload` sends `{giftcard: {...}}` for it; `lineUnitOre` returns its value; discount groups and the on-screen moms preview use food lines only (mirror of Task 1).
- `api`: `payGiftCard(token, saleId, code) → GiftPayResult`; `checkGiftCard(token, code) → GiftCheck`; `giftCardCodesForSale(token, saleId) → {card_id, code, value_ore, valid_until}[]`; `findGiftCard(storeId, code) → GiftCardInfo | null`; `setGiftCard(storeId, cardId, active, validUntil)`; `getSale` also returns the sale's gift card payments with `last4` and balance left (read `payments` + `gift_cards.code_last4`; balance via `check`-style function or a new `gift_card_balances(p_token, p_ids uuid[])` — implementer's call, one call per receipt).
- `PeriodReport` gains `methods.giftcard_in_ore/out_ore` and `gift_cards`.
- [ ] **Step 1:** Unit tests (normalize `' hgc 7k4m-q2xd '` → `'7K4MQ2XD'`; a basket with burger + card + 10 % shows total 258,50 and moms 11,70; RPC argument shapes; refund preview: a gift card line shows its full value, no discount share). **Step 2:** RED. **Step 3:** Implement. **Step 4:** `npx vitest run` and `npx tsc --noEmit` clean. **Step 5:** Commit `"App: gift card rules and API"`.

### Task 5: App — camera scanning

**Files:** Create `src/scanner.ts`, `tests/scanner.test.ts`; modify `src/screens/sell.ts` (voucher box), `package.json` (`jsqr`), `ios/App/App/Info.plist` (`NSCameraUsageDescription` = "Harmony POS uses the camera to scan voucher and gift card QR codes.").

**Interfaces (produces):** `scanButton(input: HTMLInputElement): HTMLButtonElement` — a "Scan" button placed next to a code box; opens a camera window (`navigator.mediaDevices.getUserMedia({video: {facingMode: 'environment'}})`), reads frames about 5 times a second with `jsQR`, puts the first code found into the box, fires `input`, stops the camera and closes. Plain messages when there is no camera or permission is refused ("No camera found." / "Camera permission was refused. You can still type the code."). Pure helper `pickCode(text: string, prefix: 'HV' | 'HGC'): string | null` accepts a raw code or a link/text containing one.
- [ ] **Step 1:** Unit tests for `pickCode`; **Step 2:** RED; **Step 3:** implement; add the Scan button to the voucher box. **Step 4:** vitest + tsc; e2e: stub `getUserMedia` with a canvas `captureStream()` showing a QR of a known voucher code → the box fills and the voucher applies. **Step 5:** Commit `"Scan QR codes with the camera"`.

### Task 6: App — selling and paying with gift cards, receipts

**Files:** Modify `src/screens/sell.ts`, `src/screens/receipt.ts`, `src/screens/card.ts` (show still to pay), `src/style.css`; e2e scenario `t-giftcards.cjs` (scratchpad) and mock routes in `e2e.cjs`.

**Behaviour:**
- Basket panel: **Gift card** button → value (kr) and valid-until (default +3 years) → a basket line "Gift card 200,00 kr." (no extras, no item discount button). **Check gift card** button → code box with Scan → balance and valid-until, or the plain reason.
- Pay buttons: Cash · Card · **Gift card** (hidden when the basket has a gift card line). Gift card → saves the order, then a box: code + Scan → "Used 80,00 kr. · Left on card 20,00 kr. · Still to pay 60,00 kr."; buttons *Another gift card* (up to 5), *Cash for the rest*, *Card for the rest*, *Cancel order* (puts the amounts back). Cash and card boxes show "To pay" = still to pay.
- Receipt: gift card lines under "Gift cards (no moms)"; for cards sold in this order a printed card per card: QR (of the code), code, value, valid-until (only when `giftCardCodesForSale` returns it, else "Gift card ••••XXXX"); payments: "Gift card ••••XXXX −80,00 · left 20,00".
- Messages: `not_paid` "That gift card's order has not been paid yet.", `expired` "That gift card has expired.", `off` "That gift card is switched off.", `empty` "That gift card has no money left.", `unknown` "That gift card code is not known.", `already_used` "That gift card is already on this order."
- [ ] **Step 1:** e2e scenario (sell card → receipt shows code and QR; pay a new order with it partly → still to pay → cash rest; check balance; refused reasons). **Step 2:** RED. **Step 3:** Implement. **Step 4:** all e2e scenarios pass. **Step 5:** Commit `"Till: sell gift cards, pay with them, gift cards on receipts"`.

### Task 7: App — refunds, reports and back office

**Files:** Modify `src/screens/orders.ts`, `src/screens/zreport.ts`, `src/screens/backoffice.ts`; create `src/screens/giftcards.ts`; tests `tests/reportview.test.ts`; e2e `t-giftcards.cjs`, `t-refund.cjs`, `t-zreport.cjs`.

**Behaviour:**
- Refund screen: an order paid with gift cards says "Goes back to: Gift card ••••XXXX 50,00 kr. · Cash 20,00 kr." for the chosen lines (worked out like Task 3; the server's answer is what counts). A sold gift card line can be chosen only when unused (else greyed with "already used").
- Z/X report: "Gift cards" block — sold (count, amount), refunded, paid with gift cards, put back on cards; "Sales" is food only; payment methods include gift cards.
- Back office → **Gift cards** tab (manager): code box + Scan → value, balance, valid-until, active, history (kind, amount, order no, time); *Switch off* / *Switch on*; *Change valid-until*.
- [ ] **Step 1:** Tests/e2e. **Step 2:** RED. **Step 3:** Implement. **Step 4:** vitest, tsc, all e2e. **Step 5:** Commit `"Gift cards in refunds, reports and the back office"`.

### Task 8: Go-live
- [ ] Mutation check on the new SQL (remove the row lock, the `not_paid` check, the moms exclusion, the newest-first order, the cancel trigger → each must turn a test red).
- [ ] Final whole-branch review; fix Critical/Important with RED→GREEN tests.
- [ ] Show the owner the database change in plain words; apply live only after their OK; rename the migration to its live version; check live hashes, grants (anon gets nothing, `private.gift_card_codes` unreadable), advisors; commit, push, fast-forward `main`.
- [ ] Mac test steps (`git pull`, `npm install` for `jsqr`, `npm run dev`).
