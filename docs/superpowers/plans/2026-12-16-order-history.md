# Order and Sales History Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Back office History tab (date range, filters, totals with profit, order detail with costs, CSV download), a till order list where cashiers see today only, and food cost hidden from non-managers.

**Architecture:** Manager-only `security definer` functions do the filtering, sums and paging; the till's list goes through a staff-code-checked function. `sale_lines.cost_ore` loses its direct read grant. Pure TS helpers build the CSV and labels; screens follow the existing back office pattern.

**Tech Stack:** Postgres (Supabase), Vite + vanilla TS, supabase-js v2, Vitest, Playwright e2e on the scratchpad mock.

**Spec:** `docs/superpowers/specs/2026-12-16-order-history-design.md`

## Global Constraints

- Money in øre; shown with `formatKr` (da-DK, "6.800,00 kr.").
- Profit = sales excl. moms − recorded food cost; gift card lines are not food (count in total, not in excl. moms or profit).
- Lines of kind item/choice with `cost_ore` null count as "no cost"; totals add only recorded costs.
- Refund rows are negative in every sum; cancelled and pending orders are never listed.
- Range at most one year; errors exactly: `the end date is before the start date`, `choose at most one year`, `not allowed` (errcode 42501).
- Cashier asking the till for another day: `only a manager can look at earlier days`.
- Download over 10.000 orders: `too many orders to download; choose fewer days`.
- Page size 50.
- No screenshots or image files anywhere (the user's instruction): e2e must not call `screenshot`.
- Exact UI words: tab `History`; buttons `Show`, `Show more`, `Download`, `Print copy`; totals labels `Orders`, `Sales excl. moms`, `Food cost`, `Profit`, `Margin`; missing note `<n> items sold without a recorded cost`.

## Review Focus

1. An order paid partly by gift card and partly cash must match both the cash and the gift card filter. Test in Task 1.
2. A refund made today of yesterday's order: listed on today's business day, negative, showing the original order number. Test in Task 1.
3. Item names with `;`, `"` or line breaks in the CSV must not shift columns. Test in Task 2.
4. "Show more" must keep the same filters and range and not repeat rows. Test in Task 3 (e2e).
5. The till account reading `sale_lines.cost_ore` directly gets permission denied, while every existing till query still works. Test in Task 1 plus the full e2e run.

---

### Task 1: Database — hide costs, till order list, history functions

**Files:**
- Create: `supabase/migrations/20261216180000_order_history.sql`
- Create: `supabase/tests/99_history.sql`
- Modify: `supabase/tests/98_food_cost.sql` (any read of `cost_ore` as `authenticated` moves after `reset role`)

**Interfaces:**
- Produces:
  - `public.till_orders(p_token text, p_day date) returns jsonb`: array of `{id, order_no, business_day, kind, refers_to, dine, status, total_ore, created_at, finished_at, methods: text[]}`, newest order no. first, all statuses (as `listOrders` today). A cashier session with `p_day` ≠ today's business day → `only a manager can look at earlier days`.
  - `public.order_history(p_store uuid, p_from date, p_to date, p_filters jsonb, p_page int) returns jsonb`:
    `{totals: {orders, net_ex_vat_ore, cost_ore, profit_ore, missing_lines}, rows: [...], has_more: bool}`.
    Filters (all optional): `staff_id uuid`, `method` ('cash'|'card'|'giftcard'), `dine` ('eat_in'|'takeaway'), `kind` ('sale'|'refund'), `order_no int`.
    Row: `{id, business_day, order_no, finished_at, kind, refers_to, original_order_no, original_business_day, staff_name, summary, total_ore, net_ex_vat_ore, cost_ore, profit_ore, missing}`. Refund rows have negative `total_ore`, `net_ex_vat_ore`, `cost_ore`, `profit_ore`. `summary` = top-level lines as `2× Classic Burger, Coke`, cut to 80 letters with `…`. `orders` = the number of matching rows (sales and refunds).
    `p_page` 0-based, 50 rows, ordered by `finished_at desc, order_no desc`; `p_page` null = every row (download), more than 10000 → `too many orders to download; choose fewer days`.
  - `public.order_costs(p_store uuid, p_sale uuid) returns jsonb`: `[{line_no, cost_ore}]` for that order (admin only).
  - `sale_lines`: `authenticated` keeps select on every column except `cost_ore`.

- [ ] **Step 1: Write `99_history.sql`** using the 98 test's set-up style (owner + manager with back office unlocked, a cashier and a manager staff session on the till account, a burger with a recipe costing 1920, Coke without a recipe). Sales: A burger cash on day D-1; B burger + Coke paid 50 kr gift card + rest cash on day D; C Coke card, takeaway, on D; refund of A made on D; one cancelled order. Assertions:
  - `order_history(store, D-1, D, '{}', 0)`: 4 rows (A, B, C, refund of A), not the cancelled one; refund row has `original_order_no` = A's, negative money; totals.cost_ore = 1920 (A) + 1920 (B) − 1920 (refund) = 1920; `missing_lines` = 2 (B's Coke, C's Coke).
  - `method: 'giftcard'` → only B; `method: 'cash'` → A, B, refund; `kind: 'refund'` → 1 row; `dine: 'takeaway'` → C; `order_no` filter → that order; `staff_id` filter.
  - Paging: with 51 extra cash sales on D, page 0 has 50 rows and `has_more` true, page 1 the rest and false; no id appears twice.
  - Errors: reversed dates, 366 days, till account → `not allowed`.
  - `till_orders(cashier_token, D)` works; `(cashier_token, D-1)` → `only a manager can look at earlier days`; `(manager_token, D-1)` works.
  - As the till account: `select cost_ore from public.sale_lines` → permission denied; `select line_no, name from public.sale_lines` works.
  - `order_costs` gives B's burger line 1920 and Coke null; till account → `not allowed`.

- [ ] **Step 2: Run** `PGHOST=/tmp/harmony-pg bash supabase/tests/run.sh`. Expected: `FAIL supabase/tests/99_history.sql` (functions missing), others PASS.

- [ ] **Step 3: Write the migration.** Column rights: `revoke select on public.sale_lines from authenticated; grant select (<every column but cost_ore>) on public.sale_lines to authenticated;`. Functions `security definer`, `search_path = ''`, revoked from public/anon, granted to authenticated; admin check `private.is_store_admin`; till check `private.session_staff(p_token)` with role 'cashier' limited to `private.business_day_at(store, now())`. Move 98's direct `cost_ore` reads after `reset role`.

- [ ] **Step 4: Run** the DB suite. Expected: 15 PASS lines (today's 14 plus 99), no FAIL.

- [ ] **Step 5: Commit** "Database: order history with profit; till list checks the staff code; food cost hidden from the till".

### Task 2: History helpers and API

**Files:**
- Create: `src/history.ts`, `tests/history.test.ts`
- Modify: `src/api.ts`

**Interfaces:**
- Consumes: Task 1 functions.
- Produces:
  - `api.orderHistory(storeId, from, to, filters: HistoryFilters, page: number | null): Promise<HistoryResult>`; `api.orderCosts(storeId, saleId): Promise<Map<number, number | null>>`; `api.listOrders(storeId, day, token)` now calls `till_orders` (signature gains `token`).
  - Types in `src/api.ts`: `HistoryFilters { staff_id?, method?, dine?, kind?, order_no? }`, `HistoryRow` and `HistoryResult` matching Task 1.
  - `src/history.ts`: `historyCsv(rows: HistoryRow[]): string` and `lastDays(today: string, n: number): { from: string; to: string }`.

- [ ] **Step 1: Tests in `tests/history.test.ts`:**
  - `historyCsv` starts with the UTF-8 BOM `﻿`, uses `;` between fields and `\r\n` between lines; header exactly `Day;Time;Order;Kind;Staff;Items;Total;Sales excl. moms;Food cost;Profit`; money as `68,00` (no `kr.`, no thousands dot: `6800,00`), negative refunds as `-85,00`; a missing cost cell is empty; a summary `Burger; "big"\nx` is quoted as `"Burger; ""big"" x"` (line break turned into a space).
  - `lastDays('2026-12-16', 7)` → `{ from: '2026-12-10', to: '2026-12-16' }`; across a month end `lastDays('2026-03-02', 7)` → from `2026-02-24`.
- [ ] **Step 2: Run** `npx vitest run tests/history.test.ts`. Expected: FAIL (module missing).
- [ ] **Step 3: Implement** `src/history.ts` and the api methods; update the one caller of `listOrders` (`src/screens/orders.ts`) to pass `who.token`.
- [ ] **Step 4: Run** `npx vitest run` and `npx tsc --noEmit -p .`. Expected: all pass, tsc clean.
- [ ] **Step 5: Commit** "History helpers and API".

### Task 3: Screens — Back office History, till order list for cashiers

**Files:**
- Create: `src/screens/history.ts`
- Modify: `src/screens/backoffice.ts` (tab `history` after Reports), `src/screens/orders.ts`, `src/style.css`
- Test: e2e `t-history.cjs` (new); scratchpad mock `e2e.cjs` gets `order_history`, `order_costs`, `till_orders`

**Interfaces:**
- Consumes: Task 2 API and helpers; existing `receiptHtml`, `api.getSale`, `api.getRefunds`.

- [ ] **Step 1: Write `t-history.cjs` (no screenshots):**
  1. Manager → Back office: tab order has `history` right after `reports`. History opens with from/to = last 7 days ending today and calls `order_history` with page 0.
  2. Totals show `Orders`, `Sales excl. moms`, `Food cost`, `Profit`, `Margin` from the mock answer; the missing note reads `2 items sold without a recorded cost`.
  3. Rows show day, time, order no., staff, summary, total, food cost, profit; a refund row shows a minus amount and `refund of #<n>`.
  4. Choosing staff, method `Gift card`, `Takeaway`, `Refunds` and typing an order no., then `Show`, sends exactly those filters.
  5. `Show more` asks for page 1 with the same filters and appends rows; it disappears when `has_more` is false.
  6. Opening an order shows its receipt with a food cost per line (from `order_costs`) and `Print copy`.
  7. `Download` sends `p_page: null` and saves a file named `history-<from>-<to>.csv` whose first line is the CSV header (use Playwright's download event).
  8. A cashier on the till: `Orders & refunds` has no day picker and calls `till_orders` for today; the cashier never sees the History tab; no request goes to `order_history` or `order_costs`.
  9. A manager on the till still has the day picker; picking yesterday calls `till_orders` with that day.
- [ ] **Step 2: Run** `cd scratchpad && NODE_PATH=$(npm root -g) node e2e.cjs ./t-history.cjs`. Expected: FAIL.
- [ ] **Step 3: Implement.** Filters row: dates, staff select (`Everyone` + staff), method select (`Any payment`, `Cash`, `Card`, `Gift card`), eat-in/takeaway select (`Eat in and takeaway`, `Eat in`, `Takeaway`), kind select (`Sales and refunds`, `Sales`, `Refunds`), order no. input, `Show`, `Download`. Server messages show in the error box. Back from an order keeps the list, filters and loaded pages.
- [ ] **Step 4: Run** vitest, tsc and every e2e scenario. Expected: all pass.
- [ ] **Step 5: Commit** "Back office: order history with profit; cashiers see today's orders only".

### Task 4: Go-live

- [ ] **Step 1: Full checks:** DB suite all PASS, vitest, tsc, every e2e scenario; then a self-review of the branch against the spec and the Review Focus list.
- [ ] **Step 2: Live change.** Explain the database change in plain words and ask "Apply history change?". Only after a yes: apply the migration with its exact content; rename the file to its live version; compare md5 of `till_orders`, `order_history`, `order_costs` with the local copies; check `has_column_privilege('authenticated','public.sale_lines','cost_ore','select')` is false and another column true; 0 broken sale hashes; anon can execute none of the new functions; security advisors show only the 3 expected new entries.
- [ ] **Step 3:** Commit, push, fast-forward main. Tell the user how to test on their Mac.
