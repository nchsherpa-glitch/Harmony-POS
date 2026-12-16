# Online Orders (step 1, shop side) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The shop side of paid online pickup orders: an owner-assigned "Online orders" tick, an open/delay/pause/close control on the kitchen display, slot limits, and a (not yet callable) way to record a paid online order that shows on the kitchen display, the till's books and the reports.

**Architecture:** Two migrations' worth of SQL in one file:
- online status in `settings` with `private.online_status` / `public.set_online_status`;
- online orders as `sales.channel = 'online'` recorded by `private.record_online_order`, callable by no role.

The food-pricing loop of `create_sale` moves into a shared helper, so online orders price exactly like the till. The front end gets the tick, a kitchen control bar, ONLINE tickets, and report/receipt/history labels.

**Tech Stack:** Postgres 16 / Supabase (plpgsql, RLS), Vite + vanilla TS, Vitest, Playwright e2e against a mocked Supabase.

**Spec:** `docs/superpowers/specs/2026-12-17-online-orders-design.md`

## Global Constraints

- **Permission key:** `online`, label "Turn online orders on, off or delay them (kitchen screen)", till group, last in both `private.perm_keys()` and `src/perms.ts`.
- **Allowed steps:** delay 15/30/45 min, pause 15/30/60 min. "Close for today" ends at the business-day change.
- **Slot limit:** `online_slot_max` 1–20, default 3. A slot is 15 minutes. Earliest pickup = now + `kitchen_target_min` + `delay_min`, rounded up to the next 5 minutes.
- **No new function executable by `anon`.** `private.record_online_order` is executable by no role.
- **Database rules:**
  - every function is `security definer set search_path = ''`;
  - revoke public/anon, grant authenticated (public functions only);
  - money is integer øre;
  - every change is written to `audit_log`.
- **Front end:** Charcoal & Ember variables only (`--ok`, `--mustard`, `--late` for the status), 48 px tap targets, and `t-audit.cjs` stays green.
- **Customer data:** only the customer's name (1–40 chars) is stored, no phone or e-mail.
- **Refund refusal message:** "Online orders are refunded through the app's payment company — coming with the app."
- **No screenshots or image files.**

## Review Focus

1. `create_sale` after the pricing refactor gives byte-identical lines, totals, discounts and gift cards for every existing test. Task 2 runs the whole DB suite before and after.
2. Online sale with `staff_id` null in every reader that joins `public.staff`: till_orders, order_history, order_detail, the reports' staff breakdown, z report. A reader must not drop the order or crash. Task 2's test reads an online order through each.
3. The hash chain stays valid with online sales mixed in (bad_hash = 0). Task 2's test checks it.
4. A pause that ran out, or a "closed" from yesterday, reads as open both in `online_status` and in `record_online_order`. Task 1's test checks this by moving the stored times into the past.
5. Two online orders racing for the last place in a slot. `record_online_order` locks the store row before counting the slot. Task 2's test fills a slot to the max, and the next order is refused.

---

### Task 1: Online tick and online status (database)

**Files:**
- Create: `supabase/migrations/20261217100000_online_orders.sql` (both DB tasks write here; rename to the live version when applying)
- Create: `supabase/tests/99i_online_status.sql`

**Interfaces:**
- Produces:
  - `private.perm_keys()`, now with `'online'` last.
  - `settings` columns:
    - `online_mode text not null default 'open' check in ('open','delayed','paused','closed')`
    - `online_delay_min int not null default 0`
    - `online_paused_until timestamptz`
    - `online_closed_day date`
    - `online_slot_max int not null default 3 check 1..20`
  - `private.online_status(p_store uuid) returns jsonb` → `{state, delay_min, reopens_at, earliest_pickup, slot_max}`.
    - `state` is in `open|delayed|paused|closed`.
    - `reopens_at` is set only for `paused`.
    - `earliest_pickup` is null unless the state is open or delayed.
  - `public.set_online_status(p_token text, p_action text, p_minutes int) returns jsonb`, which returns the new status.
  - `public.set_online_slot_max(p_store uuid, p_max int) returns int`.
  - `kitchen_today` also returns `online` (the status), and `kitchen_today` / `kitchen_orders` accept `kitchen` OR `online`.

- [ ] **Step 1: Write the failing test** `99i_online_status.sql`, in the style of `99g_kitchen_display.sql` (t.* helpers, `begin … rollback`). It asserts:
  - A role with `online` (no `kitchen`) can call `set_online_status(token,'pause',30)`. The result has `state = 'paused'` and `reopens_at` within 30 min ± 5 s.
  - A cashier without the tick gets 'not allowed' (42501).
  - `'delay',20` → 'choose 15, 30 or 45 minutes'. `'pause',45` → 'choose 15, 30 or 60 minutes'. `'nonsense'` → 'unknown online action'.
  - `delay 30` → `state='delayed'`, `delay_min=30`. `earliest_pickup` = ceil5(now + target + 30 min).
  - Set `online_paused_until = now() - interval '1 minute'` directly; `online_status` reads `open`.
  - `close_today` → `closed`. Set `online_closed_day = yesterday's business day`; it reads `open`.
  - The audit_log has an `online_status` row `{from,to,minutes}`. Pressing `open` while open adds no row.
  - `kitchen_today` contains `online.state`. A role with only `online` can call `kitchen_today`.
  - `set_online_slot_max` as owner: 5 → 5, and `online_status.slot_max = 5`. 0 → 'choose 1 to 20 orders'. A non-owner gets 'only the owner can change settings'.
  - `anon` has no execute on the two new public functions.
  - `save_role` accepts `'online'`.

- [ ] **Step 2: Run** `PGHOST=/tmp/harmony-pg PGUSER=postgres bash supabase/tests/run.sh`.
  Expected: 99i FAIL (function does not exist). All others PASS.

- [ ] **Step 3: Implement in the migration.**
  - Recreate `perm_keys`, the settings columns, `online_status`, `set_online_status` (audit `online_status`), and `set_online_slot_max` (the owner guard copied from `save_settings`; audit `online_slot_max` {from,to}).
  - Recreate `kitchen_today` and `kitchen_orders` from their latest definitions (20261216204950 / 20261216173028), with the check `staff_can(...,'kitchen') or staff_can(...,'online')`. `kitchen_today` adds `'online', private.online_status(store)`.
  - `close_today` stores `online_closed_day = private.business_day_at(store, now())`.
  - `open` clears the delay, the pause and the closed day.

- [ ] **Step 4: Run the suite.** Expected: all PASS, including 99i.

- [ ] **Step 5: Commit** "Online orders: the tick and the open/delay/pause/close status".

### Task 2: Recording a paid online order (database)

**Files:**
- Modify: `supabase/migrations/20261217100000_online_orders.sql`
- Create: `supabase/tests/99j_online_orders.sql`

**Interfaces:**
- Consumes: `private.online_status` (Task 1).
- Produces:
  - `sales.channel text not null default 'till' check in ('till','online')`, `sales.customer_name text`, `sales.pickup_at timestamptz`.
  - A check constraint `(channel = 'online') or (staff_id is not null and user_id is not null)`, with `staff_id` and `user_id` dropped to nullable.
  - The payments method check gets `'online'`.
  - `private.price_food_line(p_store uuid, p_line jsonb, p_start int) returns jsonb`. It returns the array of line objects for one top-level item or meal: its choices, extras and leave-outs, numbered from `p_start + 1`, with the same keys `create_sale` builds today. `public.create_sale` uses it for every non-gift-card line, and nothing else in `create_sale` changes.
  - `private.record_online_order(p_store uuid, p_order jsonb) returns jsonb` → `{ok:true, sale_id, order_no, pickup_at}`. Execute is revoked from public, anon and authenticated.
  - Readers return `channel`, `customer_name` and `pickup_at` per sale: `kitchen_orders`, `till_orders`, `order_history`, `order_detail`.
  - `order_history` filter `p_filters->>'channel'` accepts `'online'`.
  - `private.period_report` `methods` adds `online_in_ore` and `online_out_ore`.

- [ ] **Step 1: Write the failing test** `99j_online_orders.sql`. It uses a helper `o(jsonb)` calling `private.record_online_order` as superuser. It asserts:
  - With the menu from `10_menu.sql`, an order of 1 burger + 1 meal with choices and an extra, `paid_ore` = the menu total, a valid `pickup_at` and `payment_ref 'pay_1'`:
    - it returns ok;
    - the sale has `channel='online'`, `dine='takeaway'`, `status='paid'`, `staff_id` null;
    - the lines are identical to what `create_sale` makes for the same lines (compare name, qty and line_total_ore);
    - there is one payment `method='online'`, `external_ref='pay_1'`;
    - there is a kitchen ticket `new`;
    - the audit row `online_order` exists;
    - the order_no is the next one after the till's last.
  - Refusals, each with its message:
    - paused → 'online orders are paused';
    - closed → 'online orders are closed for today';
    - pickup before earliest → 'that pickup time is too early';
    - pickup after the business-day end → 'pickup must be today';
    - slot full (set `online_slot_max` 1, and an order already in that slot) → 'that pickup time is full';
    - sold-out item → '% is sold out';
    - `paid_ore` off by 1 → 'the paid amount does not match the menu prices';
    - `'pay_1'` reused → 'that payment was already used';
    - name '' or 41 chars → 'give a name of 1 to 40 characters';
    - a giftcard line → 'gift cards can''t be bought online yet'.
  - Delayed 30 → an earliest pickup 30 min later is enforced.
  - bad_hash = 0 after mixing till and online sales.
  - As the till account:
    - `kitchen_orders` shows the order with `channel`, `customer_name` and `pickup_at`;
    - `till_orders` and `order_detail` read it;
    - `x_report.methods.online_in_ore` = its total, and expected cash is unchanged;
    - `create_refund` on it raises the Global Constraints refusal message.
  - As the owner in the back office: `order_history` with `{"channel":"online"}` returns exactly it.
  - `close_day` succeeds and its Z `report.methods.online_in_ore` is right.
  - `has_function_privilege('authenticated','private.record_online_order(uuid,jsonb)','execute')` is false.

- [ ] **Step 2: Run the suite.** Expected: 99j FAIL. All others PASS. Note the PASS list for the later comparison.

- [ ] **Step 3: Extract `private.price_food_line`** from `create_sale` (latest in `20261216105240_food_cost.sql`). Recreate `create_sale` calling it, keeping `v_top`, `v_all_top` and `v_pos` bookkeeping. Run the suite: every test that passed in Step 2 still PASSES.

- [ ] **Step 4: Implement the table changes and `record_online_order`.**
  - Lock the `stores` row first (as `finish_sale` does), so slot counting is serialised.
  - Price the order with `price_food_line`. VAT as in `create_sale`. Next number from `order_counters`.
  - Insert the sale (channel online, staff/user null) and its lines via `private.with_costs`. Insert the payment.
  - `perform private.finish_sale(v_sale,'paid')`; insert the kitchen ticket; audit `online_order` {order_no,total_ore,pickup_at}.
  - Make `payment_ref` unique per shop with a partial unique index on `payments(store_id, external_ref) where method = 'online'`, and raise the friendly message by checking first.

- [ ] **Step 5: Recreate the readers** from their latest definitions, with the new fields, `left join` to staff wherever a sale's staff is joined, and the channel filter:
  - `kitchen_orders` (from Task 1);
  - `till_orders`, `order_history` (20261216140018), `order_detail` (20261216140141);
  - `private.period_report` (20261216102014) methods;
  - `create_refund` refusal check at the top, after the sale is found.

- [ ] **Step 6: Run the suite.** Expected: all PASS (24 files).

- [ ] **Step 7: Commit** "Online orders: recording a paid online order in the till's books".

### Task 3: Tick, API and kitchen logic (front end, no screens)

**Files:**
- Modify: `src/perms.ts`, `src/api.ts`, `src/kitchen.ts`, `src/logic.ts` (refund message mapping, if messages are mapped there)
- Test: `tests/perms.test.ts`, `tests/api.test.ts`, `tests/kitchen.test.ts`

**Interfaces:**
- Consumes: the Task 1 and 2 SQL names.
- Produces:
  - `PermKey` gets `'online'`, and `PERMS` gets the Global Constraints label last.
  - `showsWelcome` is true for `online`. `opensKitchen(perms): boolean` is `kitchen || online`.
  - `interface OnlineStatus { state: 'open'|'delayed'|'paused'|'closed'; delay_min: number; reopens_at: string|null; earliest_pickup: string|null; slot_max: number }`.
  - `KitchenToday.online: OnlineStatus` (default `{state:'open',delay_min:0,reopens_at:null,earliest_pickup:null,slot_max:3}` when missing).
  - `KitchenTicket` gets `channel: 'till'|'online'`, `customer_name: string|null`, `pickup_at: string|null` (defaults `'till'`, null, null).
  - `api.setOnlineStatus(token, action: 'open'|'delay'|'pause'|'close_today', minutes?: number): Promise<OnlineStatus>`.
  - `api.setOnlineSlotMax(storeId, max): Promise<number>`.
  - In `src/kitchen.ts`:
    - `onlineLine(s: OnlineStatus, nowMs: number): string`, which gives exactly
      - "Open"
      - "Delayed +30 min (orders ready from 19:05)"
      - "Paused – opens 18:45 (12 min left)"
      - "Closed today"
    - `dueMs(t: KitchenTicket, targetMin: number): number`, which is the pickup time for online tickets and paid + target for till tickets.
    - `isLate` keeps its signature, and a new `isTicketLate(t, nowMs, targetMin)` uses `dueMs`.
    - `startsSoon(t, nowMs, targetMin): boolean`, which is true when an online ticket's pickup is more than `targetMin` away (the dimmed ticket).

- [ ] **Step 1: Write failing tests** for each function above, with these values:
  - paused until now + 12 min at 18:33 → "Paused – opens 18:45 (12 min left)";
  - an online ticket with pickup 19:00 is late at 19:00:01 and not at 18:59;
  - `startsSoon` is true at 18:40 for pickup 19:00 with target 10;
  - `can(['online'], 'online')`, and `opensKitchen(['online'])` is true;
  - `api.setOnlineStatus` calls rpc `set_online_status` with `{p_token, p_action, p_minutes}`;
  - `kitchenToday` defaults apply when `online` is missing.

- [ ] **Step 2: Run** `npx vitest run`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement.** Times are shown in the shop's local time, the way `src/kitchen.ts` already formats clocks.
- [ ] **Step 4: Run** `npx vitest run && npx tsc --noEmit`. Expected: all PASS, tsc clean.
- [ ] **Step 5: Commit** "Online orders: tick, API and kitchen helpers".

### Task 4: Kitchen display: control bar and ONLINE tickets

**Files:**
- Modify: `src/screens/kitchen.ts`, `src/screens/pin.ts` (Kitchen button uses `opensKitchen`), `src/style.css`
- Test: scratchpad `t-online.cjs` (new) and `e2e.cjs` (mock rpc `set_online_status`, plus `online` in `kitchen_today` and one online ticket in `kitchen_orders`)

**Interfaces:**
- Consumes: everything from Task 3.

- [ ] **Step 1: Write the failing e2e `t-online.cjs`.** It asserts:
  - `#online-bar` shows "Open".
  - With the `online` tick:
    - buttons `#on-delay-15/30/45`, `#on-pause-15/30/60` and `#on-close` exist;
    - clicking `#on-pause-30` sends rpc `set_online_status` with `p_action:'pause', p_minutes:30`;
    - the bar then shows "Paused – opens";
    - `#on-open` appears.
  - `#on-close` needs the confirm "Close online orders until tomorrow?" to be accepted (`page.once('dialog', d => d.accept())`).
  - Without the tick, no buttons are shown and the status text still shows.
  - The online ticket has `.k-online` with the text "ONLINE", the customer's name and "for 19:00". With pickup in the past it has class `late`. With pickup far ahead it has class `soon` and "starts 18:50".
  - Tickets are ordered by `dueMs`.
- [ ] **Step 2: Run** `node e2e.cjs ./t-online.cjs`. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - The bar goes at the top of the kitchen screen, above the tickets. Its status dot colour is `--ok`, `--mustard` or `--late`.
  - It redraws on the existing 15 s clock.
  - The bar's buttons are min 48 px and may wrap on narrow screens.
  - `.ticket.soon` is dimmed with opacity 0.6 (text contrast must still pass `t-audit.cjs`; if not, use `--panel-muted` borders instead of opacity).
- [ ] **Step 4: Run** `bash runall.sh`. Expected: all e2e pass, including t-online and t-audit.
- [ ] **Step 5: Commit** "Online orders: control bar and ONLINE tickets on the kitchen display".

### Task 5: Till, receipt, reports, history, settings, roles

**Files:**
- Modify:
  - `src/screens/orders.ts` (ONLINE tag + name);
  - `src/screens/receipt.ts` ("Paid online" payment line);
  - `src/zreport.ts` / `src/screens/reports.ts` (an "Online" line from `online_in_ore` / `online_out_ore`, shown only when not 0);
  - `src/screens/history.ts` + `src/history.ts` (filter "Online" → `channel:'online'`);
  - `src/screens/settings.ts` ("Online orders per 15 minutes" number 1–20 with its own Save → `setOnlineSlotMax`);
  - `src/screens/refund.ts` or `src/refund.ts` (refund button disabled for online sales, with the refusal message);
  - `src/screens/roles.ts`, which gets the new tick automatically from `PERMS`; check only.
- Test: `tests/receipt.test.ts`, `tests/zreport.test.ts`, `tests/history.test.ts`, `tests/refund.test.ts`, and e2e `t-online.cjs` additions.

- [ ] **Step 1: Write failing tests:**
  - the receipt for a sale with a payment `method:'online'` contains "Paid online";
  - the Z/X view with `online_in_ore: 12900` shows "Online" with "129,00 kr.", and with 0 shows no Online line;
  - the history filter builder gives `{channel:'online'}`;
  - the refund helper says the sale can't be refunded, with the exact message, for `channel:'online'`;
  - e2e:
    - the Settings slot field saves 5 via rpc `set_online_slot_max` `{p_store, p_max:5}`;
    - the orders list shows ONLINE and the name;
    - the Roles grid shows the label "Turn online orders on, off or delay them (kitchen screen)".
- [ ] **Step 2: Run** vitest and e2e. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `npx vitest run && npx tsc --noEmit && bash runall.sh`. Expected: all pass.
- [ ] **Step 5: Commit** "Online orders: till, receipts, reports, history and settings".

### Task 6: Whole-branch check

- [ ] **Step 1:** Run the DB suite, `npx vitest run`, `npx tsc --noEmit`, `npx vite build --mode test` and `runall.sh`. Expected: everything green.
- [ ] **Step 2:** Run the fingerprint and grants query on local `harmony_test`. Expected:
  - no public function executable by anon;
  - `private.record_online_order` not executable by authenticated;
  - definer count = 59 + 2 (`set_online_status`, `set_online_slot_max`) = 61.
- [ ] **Step 3:** Self-review the whole branch against the spec and the Review Focus list. Ledger the rulings.
- [ ] **Step 4:** Commit and push the branch. Not applied live until the user says "Apply online orders".
