# Part 2 — Discounts and vouchers: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Cashiers apply ready-made discounts and vouchers, managers approve custom ones; the database prices every discount, moms is on the discounted total, receipts and the Z report show discounts, and refunds give back what was actually paid.

**Architecture:** Discounts travel with the order to `create_sale` (new 4th argument `p_discounts`); the database recomputes every amount with one fixed algorithm (below) that the app mirrors only for the on-screen preview. Each applied discount is a frozen `sale_discounts` row; each top-level `sale_lines` row stores its share in `discount_ore`. Vouchers are counted while their order is pending or paid (row lock), so a cancelled order frees the use and two tills can't overuse a voucher. Custom discounts need a short-lived, single-use manager approval from `approve_discount`.

**Tech Stack:** Postgres (Supabase), pgcrypto, Vite + vanilla TS, Vitest, Playwright e2e (scratchpad mock), npm `qrcode` for printing voucher QR codes (check its current API with Context7 before use).

**Spec:** `docs/superpowers/specs/2026-12-16-codes-discounts-giftcards-design.md` (section "2. Discounts and vouchers", "Builder's calls"). Gift cards and camera scanning are Part 3.

## Global Constraints
- Money is integer øre. Percent values are whole numbers 1–100; amount values 1–1 000 000 øre (10 000 kr).
- At most 5 discounts (presets + custom + vouchers) per order. Nothing goes below 0 kr: an item discount is capped at what is left of that item, an order discount at what is left of the order.
- Every discount has a reason: a preset/voucher's name is its reason; custom discounts need a typed reason of 3–100 characters and a manager/owner approval.
- Moms = `round(total_after_discounts × rate / (100 + rate))`, the existing formula on the discounted total.
- Vouchers apply to the whole order (ruling: spec silent; keeps the voucher card simple). A voucher can be on an order once. Valid while `active`, business day ≤ `valid_until`, and (`max_uses` null or uses < `max_uses`), where uses = its sales that are pending or paid.
- Voucher codes: `HV-XXXX-XXXX` from alphabet `23456789ABCDEFGHJKMNPQRSTUVWXYZ`; typed input is matched after uppercasing and removing spaces and dashes. Codes live only in a private table; `vouchers` shows `code_last4`.
- Old sales' hashes must not change (new hash parts are added only when a sale has discounts).
- Same patterns as before: tables select-only for members; writes through `security definer` functions with `search_path=''`; revoke from public/anon; every action in `audit_log`; manager-only back office via `private.is_store_admin`.
- Error texts (exact): `'at most 5 discounts on one order'`, `'that discount is switched off'`, `'a percent discount is 1 to 100'`, `'a discount amount must be between 0,01 and 10.000 kr.'`, `'write why you give this discount'`, `'a manager must approve a custom discount'`, `'that voucher is already on this order'`, `'nothing left to discount'`; voucher check reasons `unknown | expired | used_up | off`.

### The discount algorithm (database and app must agree)
Input: `g[i]` = value of top-level line i (its own total plus all its extras/choices), in order; discounts in the order given, each `{kind: percent|amount, value, target: line i | order}`.
1. Item discounts, in list order: `left = g[i] − taken[i]`; `amt = percent ? round(left × value / 100) : min(value, left)`; `taken[i] += amt`.
2. Order discounts, in list order: `base = Σ (g[i] − taken[i])`; if `base = 0` raise `'nothing left to discount'`; `amt = percent ? round(base × value / 100) : min(value, base)`; split `amt` over lines in proportion to `g[i] − taken[i]`: `share = floor(amt × left_i / base)`, then give the leftover øre one each to lines with the largest `(amt × left_i) mod base`, ties to the lower index; `taken[i] += share`.
3. `discount_ore[i] = taken[i]`; order total = `Σ g − Σ taken`. Rounding is half away from zero (Postgres `round(numeric)`; `Math.round` on positives).

### Refund share
Refunding `q` of a top-level line with original qty `Q`, discount `D`, already refunded qty `r` and discount `d`: discount given back = `D − d` if `r + q = Q`, else `round(D × q / Q)`. The refund line stores it in `discount_ore`; refund total = Σ line totals − Σ `discount_ore`. Refunds record `{line_no, qty, discount_ore}` in `refunds.lines`.

## Review Focus
1. **A voucher at its limit used on two tills at once** → only one order gets it (row lock); the other is told `used_up`. (Task 2 test: max_uses 1, first sale pending, second create_sale refused; cancel first, second succeeds.)
2. **Item discount bigger than the item, or 100 % then another discount** → capped at the item, then `'nothing left to discount'` for an order discount on a 0 kr order. (Task 2 test)
3. **Partial refunds of a discounted line, done in two steps** → together they give back exactly what was paid, never more. (Task 3 test: 3 burgers, 10 % order discount, refund 1 then 2.)
4. **Expired, switched-off or used-up voucher typed at the till** → plain message, no discount, nothing counted. (Task 1/2 tests)
5. **A custom-discount approval reused for a second order, or by another cashier/till** → refused `'a manager must approve a custom discount'`. (Task 2 test)

---

### Task 1: Discount and voucher records (database)

**Files:** Create `supabase/migrations/20261215213810_discounts.sql`, `supabase/tests/80_discounts.sql`.

**Interfaces (produces):**
- `public.discounts(id uuid pk, store_id, name text 1–40, kind text percent|amount, value int, applies text order|item, active bool default true, sort int default 0, created_at)`; RLS select for members; frozen from direct writes.
- `public.vouchers(id uuid pk, store_id, name text 1–40, kind, value, max_uses int null (≥1), valid_until date not null, active bool, code_last4 text, created_by uuid → staff null, created_at)`; RLS select for members.
- `private.voucher_codes(voucher_id pk → vouchers, store_id, code text, lookup text, unique(store_id, lookup))`; no grants. `lookup = private.code_fingerprint(store, normalized_code)` (Part 1 helper).
- `public.save_discount(p_store, p_id, p_name, p_kind, p_value, p_applies, p_active) returns uuid` — admin; logs `discount_saved`.
- `public.save_voucher(p_store, p_id, p_name, p_kind, p_value, p_max_uses, p_valid_until, p_active) returns jsonb {id, code}` — admin; `code` only when created (generated, never chosen); kind/value can't change after creation (raise `'make a new voucher to change its value'`); logs `voucher_saved` (no code in the log).
- `public.voucher_code(p_store, p_voucher) returns text` — admin; logs `voucher_code_shown`.
- `public.list_vouchers(p_store) returns jsonb` — admin; `[{id,name,kind,value,max_uses,uses,valid_until,active,code_last4}]`, uses = pending+paid sales.
- `public.check_voucher(p_token, p_code) returns jsonb` — `{ok:true, voucher_id, name, kind, value}` or `{ok:false, reason}`; logs `voucher_checked` with ok/reason.
- `private.discount_approvals(id uuid pk, store_id, manager_id, staff_id, user_id, expires_at, used_sale uuid null)`; `public.approve_discount(p_token, p_manager uuid, p_pin text) returns jsonb` — `{ok:true, approval_id}` or `{ok:false, reason: invalid|locked|not_manager}` (answered, not raised; uses `verify_pin`); 10-minute expiry; logs `discount_approved`.
- [ ] **Step 1:** Write `80_discounts.sql` (fresh store `80000000-…08`, owner `…e8x`, till `…f8x`, cashier `'181818'`, manager `'282828'`): admin can save presets/vouchers only with unlock (`t.unlock`), cashier session can't; validation messages; `save_voucher` returns a code matching `^HV-[2-9A-HJKMNP-Z]{4}-[2-9A-HJKMNP-Z]{4}$`; `select * from private.voucher_codes` refused to authenticated; `vouchers` has no code column; `check_voucher` accepts lower-case/no-dash input, answers `expired` (valid_until yesterday), `off`, `unknown`; `approve_discount` with cashier id → `not_manager`, wrong code → `invalid`, right → ok with approval id.
- [ ] **Step 2:** Run `run.sh` → FAIL 80. **Step 3:** Implement. **Step 4:** `run.sh` all PASS. **Step 5:** Commit `"Discounts and vouchers: records, voucher codes, manager approval"`.

### Task 2: Orders with discounts (database)

**Files:** Modify the Task 1 migration; extend `80_discounts.sql`.

**Interfaces:**
- `public.sale_lines` gains `discount_ore int not null default 0 check (discount_ore >= 0)`.
- `public.sale_discounts(sale_id, store_id, n int, line_no int null, source text preset|custom|voucher, ref_id uuid null, name text, kind, value, amount_ore int, approved_by uuid null, pk(sale_id,n))`; RLS select members; frozen.
- `drop function public.create_sale(text,text,jsonb)`; `create function public.create_sale(p_token text, p_dine text, p_lines jsonb, p_discounts jsonb default '[]') returns jsonb` — same as before plus: each element `{source:'preset', discount_id, line?}` | `{source:'custom', kind, value, reason, line?, approval_id}` | `{source:'voucher', code}`; `line` is the 1-based position in `p_lines` (only for `applies='item'` presets and custom item discounts). Applies the algorithm, stores rows, sets `total_ore`/`vat_ore` after discounts, marks the approval used, returns also `discount_ore` (sum). Voucher rows are locked `for update` before counting uses.
- `private.sale_hash` replaced: lines json adds `'d'` only when `discount_ore > 0` (`jsonb_strip_nulls`), and a discounts part is appended only when the sale has `sale_discounts` (`concat_ws` skips null).
- [ ] **Step 1: Tests** (exact values, burger 6500, fries 3000, coke 2500, cheese +500):
  - Order 2×burger w/cheese (14000) + fries (3000): preset `Student 10 %` (order) + custom item `Cold fries` 10 kr (1000 øre) on line 2 (approved): item first: fries left 2000; order base 16000 → 1600 split 14000:2000 → 1400/200. Totals: total 14400, vat 2880, `discount_ore` [1400, 1200], two `sale_discounts` rows (1600 order, 1000 item).
  - Item amount 5000 on fries (3000) → capped 3000; then order 100 % → `nothing left` only when base 0 (fries-only order).
  - Leftover øre: 3 cokes as three lines (2500 each) + 10 kr off order → 334/333/333.
  - Custom without approval / expired / reused / from another session → `'a manager must approve a custom discount'`; reason `'ok'` → `'write why…'`; 6 discounts → `'at most 5…'`; switched-off preset → `'that discount is switched off'`.
  - Voucher `max_uses 1`: sale A pending with it → sale B refused (raises `'that voucher has been used up'`; other reasons: `'that voucher has expired'`, `'that voucher is switched off'`, `'that voucher code is not known'`); cancel A → B succeeds; pay B → `list_vouchers` uses 1. Same voucher twice → `'that voucher is already on this order'`.
  - Hash: a paid sale from 20_sales still matches `private.sale_hash` recomputation; a discounted paid sale's hash changes if a `sale_discounts` amount is altered by superuser (trigger disabled in test).
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** all PASS (update 20–70 calls only if signature breaks them: they pass 3 args, default covers it). **Step 5:** Commit `"Orders with discounts: priced by the database, moms after discounts"`.

### Task 3: Refunds and reports (database) + mutation check

**Files:** Modify the migration (`create or replace` of `create_refund` copied from `20261215164926_refunds.sql` and `private.period_report` from `20261215174040_zreport.sql`); extend `80_discounts.sql`.

**Interfaces:**
- `create_refund` applies the refund-share rule; refund lines carry `discount_ore`; `refunds.lines` entries gain `discount_ore`.
- `period_report` adds `'discounts': {count, amount_ore, refunded_ore, by_name:[{name, source, count, amount_ore}], by_staff:[{staff_id, name, count, amount_ore}]}` (sales of kind sale vs refund lines' `discount_ore`).
- [ ] **Step 1: Tests:** 3×burger (19500) with 10 % order discount (1950, paid 17550): refund 1 → discount share round(1950×1/3)=650, money 6500−650=5850; refund remaining 2 → disc 1300, money 11700; together 17550. Refund of an undiscounted sale unchanged. X report of a period with the Task 2 sales → `discounts.amount_ore`, per name and staff exact.
- [ ] **Step 2–4:** FAIL → implement → all PASS.
- [ ] **Step 5: Mutation check** (each must FAIL a test): no voucher row lock/limit; vat on pre-discount total; leftover øre to wrong line; approval reusable; item cap removed; refund share ignores already refunded; report ignores discounts; hash ignores discounts.
- [ ] **Step 6:** Commit `"Refunds give back what was paid; Z report shows discounts"` with mutation results.

### Task 4: App rules and API

**Files:** Create `src/discount.ts`, `tests/discount.test.ts`; modify `src/api.ts`, `src/basket.ts`, `tests/api.test.ts`.

**Interfaces:**
- `export interface DiscountReq { kind: 'percent'|'amount'; value: number; line?: number }` (line = 0-based basket index); `applyDiscounts(groups: number[], reqs: DiscountReq[]): { amounts: number[]; perLine: number[]; total: number }` — the algorithm above; throws `Error('nothing left to discount')`.
- Basket state: `BasketDiscount = { source:'preset', discount_id, name, kind, value, line? } | { source:'custom', name /*reason*/, kind, value, line?, approval_id } | { source:'voucher', code, name, kind, value }`; `toDiscountPayload(ds: BasketDiscount[]): unknown[]` (line → 1-based).
- API: `createSale(token, dine, lines, discounts = [])` → rpc with `p_discounts`; `listDiscounts(storeId)` (explicit columns), `saveDiscount`, `saveVoucher`, `voucherCode`, `listVouchers`, `checkVoucher(token, code)`, `approveDiscount(token, managerId, code)`; `getSale` also reads `discount_ore` and `sale_discounts (n, line_no, source, name, amount_ore)`; `CreatedSale` gains `discount_ore`; types `XReport/PeriodReport` gain `discounts`.
- [ ] Steps: tests first with the Task 2 numbers (16000 → 1400/1200, 334/333/333, caps), then implement, `npx vitest run` + `tsc` green, commit `"App: discount rules and API"`.

### Task 5: Till screens — Discount button, receipt, refunds, end of day

**Files:** `src/screens/sell.ts`, `src/screens/receipt.ts`, `src/screens/orders.ts`, `src/refund.ts`, `src/screens/zreport.ts`, `src/style.css`.
- [ ] Sell: `#discount` button (enabled with a non-empty basket) opens a modal: ready-made order discounts (`.disc-preset`), `#custom` (kind, value, reason, manager select `#dmgr`, `#dcode` → `approveDiscount`), `#voucher` (`#vcode` + `#vcheck` → `checkVoucher`, message for each reason). Tapping a basket line's `.line-disc` offers item presets and custom-for-this-line. Discounts show under the basket as `.disc-row` with `×` to remove; totals use `applyDiscounts`; a 6th discount is blocked with the 5-limit message. Changing the basket recomputes; if a recompute throws, show the message and drop the last discount.
- [ ] Receipt: after the lines, each discount as `name  −amount` (item ones under their line), then total and moms as stored.
- [ ] Refund screen: amounts per line = line value − its `discount_ore` share for the chosen qty (same refund-share rule in `src/refund.ts`, unit-tested).
- [ ] Z/X report printout: "Discounts (n) −amount", by name and by staff.
- [ ] `tsc`, `vitest`, `vite build` green; commit `"Till: Discount button, discounts on receipts, refunds and reports"`.

### Task 6: Back office → Discounts tab (with voucher QR card)

**Files:** Create `src/screens/discounts.ts`; modify `src/screens/backoffice.ts` (tab `discounts` for managers/owners), `package.json` (`qrcode`, `@types/qrcode`).
- [ ] Two lists: Ready-made (`#d-add`, form `#d-name`, `#d-kind`, `#d-value`, `#d-applies`, `#d-active`) and Vouchers (`#v-add`, form `#v-name`, `#v-kind`, `#v-value`, `#v-max` (empty = no limit), `#v-until` (default today + 30 days), `#v-active`; list shows uses / limit and last 4). After creating a voucher, and via "Show code" (`voucherCode`), a printable card: name, value, valid until, QR of the code, the code in large letters.
- [ ] Unit test the value parsing (`'12,50'` kr → 1250 øre; percent 1–100). Commit `"Back office: discounts and vouchers with QR cards"`.

### Task 7: Browser click-through (scratchpad)
- [ ] Mock routes for every new rpc and `sale_discounts`; scenario `t-discounts`: preset order discount → total and moms change; custom needs manager code (wrong → message); voucher typed in lower case → applied; used-up voucher → message; receipt shows discount lines; refund of a discounted line shows the reduced amount; back office creates a voucher and shows the QR card. All earlier scenarios still PASS.

### Task 8: Go live (only after the owner's OK)
- [ ] Explain in plain words; wait for OK; `apply_migration`; rename to the live version; `run.sh` PASS; live checks (no code readable, anon has nothing, advisors unchanged in kind); merge to main; Mac test steps.
