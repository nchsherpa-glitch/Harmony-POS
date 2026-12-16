# Kitchen display: timers and "Used today" Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Late orders on the kitchen screen turn red after a per-shop prep target, and the right panel shows foldable "Sold today" groups plus "Used today" ingredient amounts.

**Architecture:** One migration adds `settings.kitchen_target_min`, a checked `set_kitchen_target`, and extends `kitchen_today` to also return the target and today's ingredient use, computed from locked sales tables inside the security-definer function. Pure helpers in `src/kitchen.ts` decide "late" and format amounts; `src/screens/kitchen.ts` draws them.

**Tech Stack:** Postgres (Supabase) plpgsql, Vite + vanilla TS, Vitest, Playwright e2e against the mocked Supabase (`scratchpad/e2e.cjs`).

**Spec:** `docs/superpowers/specs/2026-12-16-kitchen-display-design.md`

## Global Constraints

- Prep target: default 10, allowed 1–120 whole minutes; error text `the target must be 1 to 120 minutes`.
- Needs the Kitchen tick: `private.staff_can(staff, 'kitchen')`, else `only a manager can use the kitchen screen` (42501), same as `kitchen_today`.
- Audit action `kitchen_target`, entity `settings`, details `{"from": old, "to": new}`.
- Late = ticket status `new` and whole minutes since paid ≥ target. `done` tickets never late.
- Amounts: g < 1000 → "840 g", else "1.35 kg" (≤ 2 decimals, trailing zeros dropped); ml likewise with "l"; pcs ≤ 1 decimal ("42 pcs", "2.5 pcs"). Used list sorted by name, case-insensitive; rows with total ≤ 0 hidden.
- Functions: `security definer`, `set search_path = ''`, execute revoked from public/anon, granted to authenticated.
- Cobalt / snow white / acid lime look; no screenshots or image files.
- The app must still work if `kitchen_today` returns no `target_min`/`used` (the e2e stand-in and the live DB before go-live): treat as 10 and `[]`.

## Review Focus

- A refund made today of yesterday's sale: subtracts today (by the refund's business day), and an ingredient going ≤ 0 disappears rather than showing a negative — pinned in Task 1.
- A leave-out on a meal choice ("No onion" under the burger inside a meal) subtracts from that choice's recipe — pinned in Task 1.
- Two shops: shop B's sales and recipes never reach shop A's list — pinned in Task 1.
- Changing the target to the same value, to 0, 121, or a decimal: same value is a no-op without an audit row; others refused — pinned in Task 1 (decimal refused by the int parameter on the app side: the editor only sends whole numbers, Task 3).
- Folded groups survive the 15 s redraw and a reload — pinned in Task 3's e2e.

---

### Task 1: Database — target, set_kitchen_target, ingredient use

**Files:**
- Create: `supabase/migrations/20261216230000_kitchen_display.sql`
- Test: `supabase/tests/99g_kitchen_display.sql`

**Interfaces:**
- Produces: `settings.kitchen_target_min int not null default 10 check (between 1 and 120)`;
  `public.set_kitchen_target(p_token text, p_minutes int) returns int` (the saved value);
  `public.kitchen_today(p_token text)` now returns `{business_day, items, target_min, used: [{ingredient_id, name, unit, qty}]}` with `qty` numeric, rows ordered by `lower(name)`.

- [ ] **Step 1: Write the failing test** `99g_kitchen_display.sql`, in the style of `90_kitchen_today.sql` (own store ids `9g…`, a second shop, `t.role`, `t.unlock`, `t.expect_error`). Set up: ingredients Patty (pcs, recipe 1 per Classic), Cheddar (g, 20 per Classic), Onion (g, 15 per Classic), Bacon (g, 30 on the Bacon extra via `set_modifier_recipe`); Classic in a meal with Coke. Sell today: 2 × Classic with Bacon; 1 meal whose Classic choice has `"remove":["onion"]`; 1 × Classic in shop B. Refund 1 Classic of the first sale. Assertions:
  - cashier: `kitchen_today` and `set_kitchen_target` → `only a manager can use the kitchen screen`;
  - manager: `target_min` = 10; `used` = Bacon 30 g (2×30 − 30: the refund copies the extra with its burger), Cheddar 40 g (3×20 − 20), Onion 15 g (3×15 − 15 leave-out − 15 refund), Patty 2 pcs; names in that order; no shop-B amounts;
  - an ingredient whose sales are fully refunded is absent;
  - `set_kitchen_target(tok, 12)` returns 12, then `kitchen_today` shows 12, one audit row `kitchen_target` with `{"from":10,"to":12}`; setting 12 again adds no audit row; 0, 121 and null → `the target must be 1 to 120 minutes`;
  - an expired token → `expired` error as other kitchen calls.

- [ ] **Step 2: Run it to make sure it fails**
  Run: `PGHOST=/tmp/harmony-pg PGUSER=postgres bash supabase/tests/run.sh`
  Expected: `FAIL supabase/tests/99g_kitchen_display.sql` (function `set_kitchen_target` does not exist).

- [ ] **Step 3: Write the migration.** `alter table public.settings add column kitchen_target_min ...`; `create or replace function public.kitchen_today` keeping its current check and `items` exactly, adding `target_min` (`coalesce` from settings, 10 when no settings row) and `used`. `used` algorithm (one query; `sign` = −1 for `kind = 'refund'`; only `status = 'paid'`, this store, this business day):
  - item/choice lines × `item_ingredients.qty` by `item_id`;
  - extra lines × `modifier_ingredients.qty` by `modifier_id`;
  - minus remove lines × the parent line's `item_ingredients.qty` for the ingredient whose `lower(name) = lower(remove.name)`;
  - sum per ingredient, keep `> 0`, join `ingredients` for name and unit.
  `set_kitchen_target`: session + kitchen check, range check, `update ... returning` old value under `for update`, audit only when changed, returns the new value. Revoke/grant per Global Constraints.

- [ ] **Step 4: Run the tests**
  Run: same as Step 2. Expected: every file `PASS`, including `99g_kitchen_display.sql` and `90_kitchen_today.sql`.

- [ ] **Step 5: Commit** — `git add supabase/migrations/20261216230000_kitchen_display.sql supabase/tests/99g_kitchen_display.sql && git commit -m "Kitchen display: prep target and ingredients used today (database)"`

### Task 2: App helpers and API

**Files:**
- Modify: `src/kitchen.ts`, `src/api.ts`
- Test: `tests/kitchen.test.ts`, `tests/api.test.ts`

**Interfaces:**
- Consumes: Task 1's `kitchen_today` shape and `set_kitchen_target`.
- Produces:
  - `export interface UsedIngredient { ingredient_id: string; name: string; unit: 'g' | 'ml' | 'pcs'; qty: number }`
  - `KitchenToday` gains `target_min: number; used: UsedIngredient[]` — `api.kitchenToday` fills 10 / `[]` when missing and turns `qty` into a number.
  - `api.setKitchenTarget(token: string, minutes: number): Promise<number>` (rpc `set_kitchen_target`, `{ p_token, p_minutes }`).
  - `isLate(paidIso: string, nowMs: number, targetMin: number): boolean` and `amountLabel(qty: number, unit: 'g' | 'ml' | 'pcs'): string` in `src/kitchen.ts`.

- [ ] **Step 1: Write the failing tests.**
  - `isLate`: paid 12:00, target 10 → false at +9.9 min, true at +10, true at +65; clock 3 min behind (−3) → false.
  - `amountLabel`: `(840,'g')`→`'840 g'`, `(1000,'g')`→`'1 kg'`, `(1350,'g')`→`'1.35 kg'`, `(1234.5,'g')`→`'1.23 kg'`, `(999.96,'g')`→`'1 kg'` (round first, then pick the unit), `(840,'ml')`→`'840 ml'`, `(2500,'ml')`→`'2.5 l'`, `(42,'pcs')`→`'42 pcs'`, `(2.25,'pcs')`→`'2.3 pcs'`, `(0.4,'g')`→`'0.4 g'`.
  - api: `kitchenToday` with rpc data lacking `target_min`/`used` returns `target_min: 10, used: []`; with `used:[{..., qty: '30.000'}]` returns `qty: 30`; `setKitchenTarget('tok', 12)` calls rpc `set_kitchen_target` with `{ p_token: 'tok', p_minutes: 12 }` and returns 12.
- [ ] **Step 2: Run** `npx vitest run tests/kitchen.test.ts tests/api.test.ts` — Expected: FAIL (`isLate` is not exported, etc.).
- [ ] **Step 3: Implement** the signatures above. g/ml below 1000 keep up to 1 decimal.
- [ ] **Step 4: Run** `npx vitest run && npx tsc --noEmit` — Expected: all pass, no type errors.
- [ ] **Step 5: Commit** — `git add src/kitchen.ts src/api.ts tests/kitchen.test.ts tests/api.test.ts && git commit -m "Kitchen display: late check, amount labels, target API"`

### Task 3: Kitchen screen

**Files:**
- Modify: `src/screens/kitchen.ts`, `src/style.css`
- Test (scratchpad, not in Git): `/tmp/claude-0/s/705561036510/scratchpad/t-kitchen.cjs`, `/tmp/claude-0/s/705561036510/scratchpad/e2e.cjs`

**Interfaces:**
- Consumes: Task 2's `isLate`, `amountLabel`, `KitchenToday.target_min/used`, `api.setKitchenTarget`.
- Produces DOM: `.ticket.late`; top bar `button#target` with text `Target 10 min`; editor `#target-edit` holding `input#target-min` (type number, min 1, max 120, step 1) and `button#target-save`, `button#target-cancel`; panel headings `Sold today` and `Used today`; `.tally-group[data-group] .tally-row.total` toggles `.folded` on the group (items hidden) with `aria-expanded`; `#used .used-row` with `<b>name</b><span>amount</span>`; empty text `No ingredients used yet today.`; folded groups stored in `localStorage['harmony.kitchen.folded']` as a JSON array of group names.

- [ ] **Step 1: Extend the e2e.** In `e2e.cjs`: `kitchen_today` mock returns `st.kitchenToday` as given (no defaults added); new mock `set_kitchen_target` (expired/kitchen checks like `kitchen_today`, 400 `the target must be 1 to 120 minutes` outside 1–120, stores `st.kitchenToday.target_min`, records `st.targetCalls`). In `t-kitchen.cjs` set `st.kitchenToday.target_min = 10` and `used: [{ingredient_id:'i1',name:'Cheddar',unit:'g',qty:1350},{ingredient_id:'i2',name:'Patty',unit:'pcs',qty:42}]`, then assert:
  - `#7` (12 min) has class `late`, `#8` (3 min) not, `#5` (done, 20 min) not; `#target` reads `Target 10 min`;
  - `#used .used-row` texts → `['Cheddar 1.35 kg', 'Patty 42 pcs']`;
  - click Burgers total row → its group `.folded`, `Classic Burger` row hidden; after `page.reload()` + back into the kitchen it is still folded; click again unfolds;
  - open `#target`, fill 15, save → `st.targetCalls` has `p_minutes: 15`, button reads `Target 15 min`, `#7` no longer `late`; fill 0, save → error message shown, button still `Target 15 min`;
  - a second run with `target_min`/`used` absent shows `Target 10 min` and `No ingredients used yet today.`
- [ ] **Step 2: Run** `npx vite build --mode test` then `cd /tmp/claude-0/s/705561036510/scratchpad && NODE_PATH=$(npm root -g) node e2e.cjs ./t-kitchen.cjs` — Expected: FAIL (no `.late`).
- [ ] **Step 3: Implement** in `kitchen.ts`: `late` class via `isLate`; clock redraw 30000 → 15000; target button + inline editor (Save sends `Math.round` of the number; refused values show the server's message via `showMessage`); aside headed `Sold today` with foldable groups, then `Used today` list. Keep the editor open across redraws (draw must not wipe it: put it outside the redrawn parts). CSS: `.ticket.late { border-color: #d62828; background: #fff1f1 }` with `.k-wait` bold red; fold arrow ▸/▾ before the group name.
- [ ] **Step 4: Run** `npx vitest run && npx tsc --noEmit && npx vite build --mode test && bash /tmp/claude-0/s/705561036510/scratchpad/runall.sh` — Expected: all vitest pass, tsc clean, every e2e passes.
- [ ] **Step 5: Commit** — `git add src/screens/kitchen.ts src/style.css && git commit -m "Kitchen display: red late orders, prep target, foldable groups, ingredients used today"`

## After the tasks

- Self-review of the whole branch (no subagents), fix Critical/Important with a failing test first.
- Explain the database change in plain words and wait for the owner's OK before applying it live; then the usual live checks (fingerprint, hash 0, grants, advisors 57 → 58).
