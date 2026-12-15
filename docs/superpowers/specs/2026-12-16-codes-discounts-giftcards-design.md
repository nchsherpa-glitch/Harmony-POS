# Code sign-in, discounts, vouchers and gift cards — design

## Intent
Make the counter faster and give the owner the money tools a burger shop uses every day:
1. **Code sign-in**: staff type only their personal code; the till knows who they are. Cashiers land on the selling screen;
   Kitchen screen and Back office are for managers and owners only.
2. **Discounts**: ready-made discounts and manager-approved custom discounts, on the whole order or one item.
3. **Vouchers** (free, promotional): a code/QR that gives a discount; limits set when the voucher is made.
4. **Gift cards** (bought by customers): sold at the till, used as a way to pay, several per order, balance kept.
Scanning QR codes uses the camera of the device the app runs on.

Order of work: (1) code sign-in → (2) discounts + vouchers → (3) gift cards + camera scanning. Each is its own database
change, shown to the owner and applied only after OK, tested and committed separately.

## Decided with the owner
- Discounts as proposed: ready-made ones usable by cashiers; custom % or amount only with manager/owner PIN; always a reason
  (a ready-made discount's name is its reason); never below 0 kr; shown on the receipt; Z report shows count, amount, per staff;
  refunds give back what was actually paid; every discount logged. No automatic discounts (happy hour, 3-for-2) or coupon rules yet.
- Both gift cards (bought) and vouchers (free) exist. Gift card = payment; voucher = discount (owner agreed after the moms note).
- Voucher limits are set by hand when the voucher is made: how many times it can be used (or no limit) and a valid-until date.
- Gift card valid-until is set when it is sold, suggested 3 years ahead, changeable.
- Several gift cards (and several vouchers) on one order.
- Camera scanning **approach A**: scanning inside the app's own screen (camera picture + QR reading in the app code), same code in
  the browser and in the packaged app. Rejected: B, a native scanner plugin (app-only, uncertain on Mac).

## Goals
### 1. Code sign-in and access
- First screen after the shop account is signed in: a number pad "Type your code". A correct code signs that person in directly.
- Cashier → selling screen. Manager/owner → a small choice: Sell (default, big) · Kitchen screen · Back office.
- Codes are **6 digits**, unique within the shop (checked when set; "that code is already taken" without saying by whom).
- Wrong codes: 5 wrong in a row pause the whole till for 1 minute, then 5 more → 5 minutes, then 15 minutes; logged.
  (Per-person lockout no longer works because a wrong code does not say who was trying.)
- Kitchen screen and Back office refuse cashiers in the database too, not only in the app.
- **Moving over**: existing 4-digit PINs cannot be turned into codes (only a scrambled form is stored). A link "First time with
  codes? Use your name and old PIN" lets each person sign in the old way once and then choose their new 6-digit code.
  Managers can also set a person's code in Back office → Staff. The old way disappears once everyone has a code.

### 2. Discounts and vouchers
- Back office → **Discounts** (manager/owner): ready-made discounts (name, % or kr., whole order or one item, on/off) and
  **Vouchers** (name, % or kr., uses allowed: number or no limit, valid until, on/off). A new voucher gets a random code like
  `HV-7K4M-Q2XD` and a printable QR card; the code is shown in full only to managers.
- Selling screen: **Discount** button → ready-made list · "Custom…" (manager + PIN) · "Voucher" (scan or type). Per item: tap a
  basket line → Discount. Several discounts and vouchers can apply; the order never goes below 0 kr, an item never below 0 kr.
- All amounts are worked out by the database from the menu and the discount rules; the till only sends which discount, which line.
- Moms is worked out on the price after discounts. Each item line remembers its share of the order discounts, so a refund gives
  back exactly what was paid for that item.
- A voucher use is counted when the order is paid; a cancelled order does not use it up. Expired, used-up or switched-off vouchers
  are refused with a plain message.
- Receipt: each discount as its own line ("Student 10 %  −9,50 kr."), totals and moms after discounts.
- Z/X report: "Discounts (count) amount", per staff member, and per discount/voucher name.

### 3. Gift cards and camera scanning
- **Selling**: "Gift card" button → value (e.g. 200 kr.) and valid-until (default 3 years) → added to the order like an item,
  with **no moms** (moms is due when the card is used). Paid with cash or card (not with another gift card). The receipt prints
  the card: QR code, code `HGC-XXXX-XXXX`, value and valid-until. A card can only be used once its sale is paid.
- **Paying**: payment screen gets **Gift card**. Scan/type → the database checks it and takes min(balance, still to pay).
  Repeat for more cards; pay the rest with cash or card. A partly paid order shows the gift cards used and "Still to pay".
  Cancelling such an order puts the amounts back on the cards.
- **Balance check**: "Check gift card" anywhere on the selling screen shows balance and valid-until.
- **Refunds** of an order paid with gift cards: back onto the same card(s) first. Refunding the gift card purchase itself is only
  allowed while the card is unused (the card is then switched off).
- Receipt of an order paid with gift cards: each card (last 4 characters), amount used, balance left.
- Z/X report: gift cards sold (count, amount, kept apart from food sales), paid with gift card, gift card refunds.
- Back office → **Gift cards**: find by code, see balance and history; switch off a lost card (manager).
- **Camera**: a "Scan" button opens a camera window on the screen; the first readable QR code fills the code box; works in the
  browser and in the app (camera permission text added to the app).

## Approaches
- **Gift cards as payment vs as discount**: payment chosen (moms is due when spent, not when sold; a discount would lower the
  moms on the food wrongly). Vouchers are free, so they lower the price and are a discount.
- **Code lookup**: (a) try the typed code against every person's scrambled PIN: slow and leaks timing; (b) a second, keyed
  lookup fingerprint next to the scrambled PIN: chosen; (c) store codes readable: rejected (anti-goal).
- **Scanning**: A in-app camera window (chosen, see above) vs B native scanner plugin.

## Builder's calls (checked by reading the design as the builder)
- Discounts and vouchers never apply to gift card lines; a % discount is worked out on the food only.
- A gift card cannot be paid with another gift card, and gift cards never give change: change is only from cash.
- An order can hold at most 5 gift cards and 5 discounts/vouchers (keeps receipts readable; easy to raise).
- Refund to gift card goes to the cards used, newest first; any rest goes back the way it was paid.
- A gift card whose valid-until has passed is refused; a manager can extend it in Back office → Gift cards (logged).
- The kitchen device: a manager signs in and opens the Kitchen screen; it stays open for the 12-hour session.
- The old name + PIN way keeps its per-person 5-minute lockout.

## Non-goals
Automatic/scheduled discounts, coupon rules, loyalty points; selling gift cards online; emailing vouchers; a separate
barcode-scanner device (it would work anyway, as it types like a keyboard); tax/government (parked, see docs/compliance).

## Anti-goals
- A price, discount or balance decided by the till instead of the database.
- A gift card that can be spent twice, or a voucher used more often than its limit, even with two tills at the same moment.
- Moms charged when a gift card is sold, or not charged when it is spent.
- A cashier opening Back office or the Kitchen screen, or giving a custom discount without a manager PIN.
- Gift card or voucher codes readable by anyone who can read the sales tables.

## Constraints (same patterns as steps 1–7)
Server-checked; tables select-only, writes through `security definer` functions with `search_path=''`; integer øre;
staff session tokens; permanent sales/lines/payments; hash chain covers new data (discount lines, gift card payments);
audit_log for every action; country rules from settings (no hard-coded 25 %); RLS per store; anon gets nothing.
Database tests + mutation checks, unit tests, browser click-through. Brand colours unchanged.

## Design notes for the builder
- **Codes**: keep `pin_hash` (bcrypt). Add a hidden `code_lookup` = HMAC-SHA256(code, per-shop secret kept in a private table),
  unique per store, never selectable. `start_staff_session_by_code(p_code)` finds the person by lookup, then checks bcrypt.
  Till-wide wrong-code counter per (store, signed-in account) with the escalating pause.
- **Discounts**: tables `discounts` (ready-made), `vouchers` (code stored hashed for lookup + last 4; full code readable only by a
  manager-only function), `sale_discounts` (sale, optional line_no, source preset|custom|voucher, ref, name, kind, value,
  amount_ore, approved_by). Top-level `sale_lines` get `discount_ore` (share of order discounts, largest-remainder rounding).
  `create_sale` takes the requested discounts; custom ones take a manager id + PIN (wrong PIN answered, not raised).
  Voucher uses are counted under a row lock when the sale is paid.
- **Gift cards**: `gift_cards` (store, code hash, last 4, hidden code for the receipt via a function, value, valid_until,
  sold_sale_id, active) and a frozen ledger `gift_card_moves` (card, sale, amount ±, kind issue|redeem|refund|cancel|void).
  Balance = sum of moves, taken under a row lock. New `sale_lines.line_type` 'giftcard' (excluded from moms base);
  payments method 'giftcard' (external_ref = card id); `pay_cash` / `card_start` charge only what is still to pay.
  `period_report` keeps gift card sales out of food sales and adds the gift card and discount figures.
- **QR**: generate with a small QR library in the app; read with getUserMedia + a JS QR decoder (check the current library API
  with Context7 when building). Capacitor: camera usage text in Info.plist.

## Left to the builder
Exact SQL, screen layouts, code alphabet (no look-alike characters), test data, library choice for QR read/write.
