# Ingredients and Food Cost Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An ingredient list with purchase prices, recipes with amounts per menu item and extra, food cost stored on every new sale line, and a Food cost report for managers.

**Architecture:**
- New admin-only tables `ingredients`, `item_ingredients` and `modifier_ingredients`, plus security definer functions that write them. Saving a recipe also rewrites `menu_items.ingredients`, so the guest/kitchen text and Leave out stay in sync.
- `create_sale` runs its finished lines through `private.with_costs`, which adds `cost_ore` to every line. Refunds copy a share of it.
- A new admin-only `public.cost_report` feeds Back office → Reports → Food cost. X/Z reports are unchanged.

**Tech Stack:** Postgres (Supabase) plpgsql, Vite + TypeScript, Vitest, Playwright e2e against the scratchpad mock.

**Spec:** `docs/superpowers/specs/2026-12-16-ingredients-food-cost-design.md`

## Global Constraints

- **One migration:** `supabase/migrations/20261216160000_food_cost.sql`. It is applied live only after the owner says "Apply food cost change".
- **Units:** `g`, `ml`, `pcs`. The form also accepts `kg` and `l`, which become ×1000 g / ml.
- **Cost per unit** = `pack_price_ore / pack_qty` as numeric. It is rounded to whole øre once per sale line (`round()`, half away from zero).
- **Purchase prices exclude moms.**
  - Margin = `(price_ex − cost) / price_ex`, where `price_ex = price_ore × 100 / (100 + tax_rate)`.
  - Shown as a whole percent.
- **Limits:**
  - Ingredient name 1–40 letters, unique per shop ignoring case; at most 200 ingredients per shop.
  - `pack_qty` between 0.001 and 100000; `pack_price_ore` between 0 and 10000000.
  - Recipe amount between 0.001 and 100000; at most 30 lines per recipe; an ingredient at most once per recipe.
- **Errors (exact):**
  - `an ingredient with that name already exists`
  - `that ingredient is used in a recipe; switch it off instead`
  - `the same ingredient is in the recipe twice`
  - `meal deals have no recipe of their own`
  - `the recipe is too long`: the joined names exceed 300 letters.
  - `choose g, ml or pcs`
  - `at most 30 ingredients in one recipe`
  - `at most 200 ingredients`
- **Line costs (`cost_ore`, int, null = not recorded):**
  - `item` / `choice`:
    - null if that menu item has no ingredient lines;
    - otherwise `round((item cost − cost of its left-out ingredients) × qty)`.
    - A left-out ingredient's cost is the cost of the recipe line with that name, case-insensitive; 0 if none.
  - `extra`: `round(modifier cost × qty)`; 0 if no lines.
  - `meal` and `remove`: 0.
  - `giftcard`: null.
- **Refund line cost:** `round(original cost_ore × refunded qty / original qty)`; null stays null.
- **Who may see costs:**
  - Ingredient tables are selectable only where `private.is_store_admin(store_id)`.
  - The till never queries them.
  - Costs never go into `period_report`, X or Z reports.
- **Wording:**
  - Back office tab: `Ingredients`.
  - Price field label: `Price (excl. moms)`.
  - Item cost line: `Cost 19,20 kr. · price excl. moms 68,00 kr. · margin 72 %`.
  - Report heading: `Food cost`.
  - Missing-cost note: `<n> items sold without a recorded cost`.
- **Unchanged rules:**
  - Integer øre for money; security definer functions with `search_path=''`; no grants to anon.
  - Explicit column lists in selects.
  - Free-text recipes keep working for items with no ingredient lines.

## Review Focus

1. **Renaming an ingredient that recipes use.** Every item using it gets new recipe text, and Leave out offers the new name (Task 1 test).
2. **Changing a price after selling.** Yesterday's report keeps yesterday's cost (Task 2 test).
3. **A Leave out on an item with a free-text recipe** (no ingredient lines). Cost stays null and nothing breaks (Task 2 test).
4. **A cashier's till sign-in reading ingredients.** It gets no rows: the back office is locked (Task 1 test).
5. **A report over days with no costs at all.** It shows the missing-cost note, not a 100 % margin (Task 2 test and Task 4 e2e).

---

### Task 1: Database: ingredients and recipes

**Files:**
- Create: `supabase/migrations/20261216160000_food_cost.sql` (sections 1–3), `supabase/tests/97_ingredients.sql`

**Interfaces:**
- Produces:
  - Tables:
    - `public.ingredients(id uuid pk, store_id, name text, unit text, pack_qty numeric, pack_price_ore int, active bool, created_at)`, unique index `(store_id, lower(name))`.
    - `public.item_ingredients(store_id, item_id → menu_items on delete cascade, ingredient_id → ingredients, qty numeric, sort int, pk(item_id, ingredient_id))`.
    - `public.modifier_ingredients(store_id, modifier_id → modifiers on delete cascade, ingredient_id, qty, sort, pk(modifier_id, ingredient_id))`.
    - RLS on all three, with one select policy each: `private.is_store_admin(store_id)`. No write grants.
  - Write functions, each starting with the same `is_store_admin` check as `save_item`:
    - `public.save_ingredient(p_store uuid, p_id uuid, p_name text, p_unit text, p_pack_qty numeric, p_pack_price_ore int, p_active boolean) returns uuid`
    - `public.delete_ingredient(p_store uuid, p_id uuid) returns void`
    - `public.set_item_recipe(p_store uuid, p_item uuid, p_lines jsonb) returns void`, where `p_lines` is `[{ingredient_id, qty}]` and replaces all lines in the given order.
    - `public.set_modifier_recipe(p_store uuid, p_modifier uuid, p_lines jsonb) returns void`
  - Helpers:
    - `private.item_cost(p_item uuid) returns numeric`: null when the item has no lines.
    - `private.modifier_cost(p_modifier uuid) returns numeric`: 0 when it has no lines.
    - `private.refresh_recipe_text(p_item uuid) returns void`: when the item has lines, sets `menu_items.ingredients` to their names joined with `E'\n'` in sort order. Raises `the recipe is too long` over 300 letters.
  - Every write goes into `audit_log` (actions `ingredient_saved`, `ingredient_deleted`, `item_recipe`, `modifier_recipe`).

- [ ] **Step 1: Write the failing `97_ingredients.sql`** (follow the 96 header: its own store `97…`, owner, till member, staff, `t.unlock`). Fixtures:
  - Buff mince g, pack 1000, 12000.
  - Bun pcs, pack 48, 9600.
  - Cheddar pcs, pack 10, 2500.
  - Onion g, pack 1000, 1500.
  - Burger item at 8500; Cheese modifier.
  - Recipe Buff mince 120, Bun 1, Cheddar 1, Onion 20.

  Assert:
  - `private.item_cost(burger) = 1920`.
  - `menu_items.ingredients = E'Buff mince\nBun\nCheddar\nOnion'`.
  - Cheese with recipe Cheddar 1 gives `private.modifier_cost = 250`; a modifier with no lines gives 0; an item with no lines gives null.
  - `save_ingredient` renaming Onion → Red onion updates the burger's text to `…\nRed onion`.
  - Each error in Global Constraints is raised by the call that should raise it:
    - duplicate name in other case;
    - delete while used (a delete when unused works);
    - the same ingredient twice;
    - a meal recipe;
    - unit `kg`;
    - 31 lines;
    - text over 300 letters.
  - An empty `set_item_recipe(…, '[]')` removes the lines and leaves `ingredients` text as it was.
  - As the till user with the back office locked: `select count(*) from public.ingredients` = 0, and `save_ingredient` raises `not allowed`.

  Run: `PGHOST=/tmp/harmony-pg bash supabase/tests/run.sh`. Expected: `FAIL supabase/tests/97_ingredients.sql`; everything else passes.

- [ ] **Step 2: Implement sections 1–3 of the migration.**
  - 1: tables, RLS and policies.
  - 2: helpers and write functions.
  - 3: revoke all from public and anon on every new function; grant execute on the four public ones to authenticated; revoke the private ones from authenticated.

  Run the tests. Expected: 13 PASS.

- [ ] **Step 3: Commit.** Message: "Database: ingredients and recipes with amounts".

### Task 2: Database: cost on every sale, refunds, Food cost report

**Files:**
- Modify: `supabase/migrations/20261216160000_food_cost.sql` (sections 4–6)
- Create: `supabase/tests/98_food_cost.sql`

**Interfaces:**
- Consumes: `private.item_cost`, `private.modifier_cost` (Task 1).
- Produces:
  - `sale_lines.cost_ore int` (nullable, `check (cost_ore >= 0)`), added with `alter table … add column` (no row update, so the frozen guard is not involved).
  - `private.with_costs(p_lines jsonb) returns jsonb`: the same lines, each with `cost_ore` per the Global Constraints.
  - `create_sale`: copied from `20261216102014_recipes.sql` section 3. It adds `v_lines := private.with_costs(v_lines);` just before the `sale_lines` insert, and the insert writes `cost_ore`.
  - `create_refund`: copied from `20261216090241_giftcards.sql` section 10. The copied lines carry `cost_ore` per the refund rule, and the insert writes it.
  - `public.cost_report(p_store uuid, p_from date, p_to date) returns jsonb`:
    - Admin only. At most 366 days, else `choose at most one year`. `p_to < p_from` → `the end date is before the start date`.
    - Paid sales and refunds with `business_day` between the dates; refunds count negative.
    - Returns:
      ```
      {from, to, net_ex_vat_ore, cost_ore, gross_profit_ore, missing_lines,
       days:  [{business_day, net_ex_vat_ore, cost_ore}],
       items: [{name, qty, cost_ore, missing}]}
      ```
    - `net_ex_vat_ore` = food total minus moms, as `period_report` does: gift card lines excluded.
    - `cost_ore` sums the non-null line costs.
    - `missing_lines` counts item/choice lines with null cost (sign-adjusted, not below 0).
    - `items` are per top-level item or choice name. Their cost includes the cost of their extras, and `missing` is true when the line had no cost.

- [ ] **Step 1: Write the failing `98_food_cost.sql`.** Same fixtures as 97 (own store `98…`), Cheese price 0 kr. with recipe Cheddar 1. Assert:
  - A sale of qty 2 burger with Cheese and remove `["Onion"]` gives line costs item 3780, extra 500, remove 0.
  - After pay_cash, a refund of 1 gives item 1890, extra 250, remove 0.
  - A fraction: an ingredient at 1000 g for 999 and an item with 7 g gives line cost 7.
  - A burger with a free-text recipe and no ingredient lines, with remove `["Onion"]`, gives item cost null and the sale succeeds.
  - A meal whose Burger choice has lines gives meal 0 and choice 1920.
  - A gift card line gives null.
  - Cancel the fraction, meal and gift card test sales before reading the report.
  - `cost_report(today, today)`:
    - `net_ex_vat_ore` 6800 (sale 17000 → 13600, refund 8500 → 6800);
    - `cost_ore` 2140, `gross_profit_ore` 4660, `missing_lines` 0;
    - the free-text sale made paid gives `missing_lines` 1.
  - Changing Buff mince's price after the sale leaves the stored `cost_ore` and the report unchanged.
  - Range errors raise their messages; the till user gets `not allowed`.
  - `x_report` JSON contains no `cost`.

  Run. Expected: 98 FAILS; the rest pass.

- [ ] **Step 2: Implement sections 4–6:**
  - 4: the column and `with_costs`.
  - 5: `create_sale` and `create_refund`.
  - 6: `cost_report` and grants: revoke from public and anon; grant `cost_report`, `create_sale` and `create_refund` to authenticated; revoke `with_costs` from authenticated.

  Run. Expected: 14 PASS.

- [ ] **Step 3: Commit.** Message: "Database: food cost on every sale and a Food cost report".

### Task 3: App logic and API

**Files:**
- Create: `src/cost.ts`, `tests/cost.test.ts`
- Modify: `src/api.ts`

**Interfaces:**
- Produces:
  - `type Unit = 'g' | 'ml' | 'pcs'`
  - `interface Ingredient { id: string; name: string; unit: Unit; pack_qty: number; pack_price_ore: number; active: boolean }`
  - `interface RecipeLine { ingredient_id: string; qty: number }`
  - `toBase(amount: number, unit: 'kg' | 'g' | 'l' | 'ml' | 'pcs'): { qty: number; unit: Unit }`
  - `unitCost(i: Ingredient): number`
  - `recipeCost(lines: RecipeLine[], ings: Ingredient[]): number`, unrounded
  - `priceExMoms(price_ore: number, rate: number): number`, rounded to øre
  - `marginPct(price_ore: number, rate: number, cost_ore: number): number | null`: null when the price excl. moms is 0
  - `costLine(price_ore: number, rate: number, cost_ore: number): string`, giving the exact wording above
  - `parseAmount(text: string): number | null`: accepts `120`, `0,5` and `0.5`; null for empty, non-numbers, ≤ 0 or > 100000.
  - api methods:
    - `listIngredients(store)`
    - `saveIngredient(store, i: Omit<Ingredient,'id'> & { id: string | null })`
    - `deleteIngredient(store, id)`
    - `listRecipes(store)`, returning `{ items: Record<string, RecipeLine[]>, modifiers: Record<string, RecipeLine[]> }` read with explicit columns from `item_ingredients` and `modifier_ingredients` ordered by sort
    - `setItemRecipe(store, item, lines)`
    - `setModifierRecipe(store, modifier, lines)`
    - `costReport(store, from, to)`
  - `ItemDraft` gains `recipe?: RecipeLine[]`. In `saveItem`:
    - when `recipe` has lines, call `set_item_recipe` and skip `set_item_ingredients`;
    - when it is `[]`, call `set_item_recipe([])` and then `set_item_ingredients` as today.

- [ ] **Step 1: Failing tests in `tests/cost.test.ts`:**
  - `toBase(1,'kg')` → `{qty:1000,unit:'g'}`; `toBase(2,'l')` → `{qty:2000,unit:'ml'}`.
  - `unitCost` 12000/1000 = 12.
  - `recipeCost` of the burger (Task 1 fixtures) = 1920.
  - `priceExMoms(8500,25)` = 6800; `marginPct(8500,25,1920)` = 72; `marginPct(0,25,10)` = null.
  - `costLine(8500,25,1920)` = `Cost 19,20 kr. · price excl. moms 68,00 kr. · margin 72 %`.
  - `parseAmount`: `'0,5'` → 0.5; `''`, `'abc'`, `'0'` → null.

  Run `npx vitest run tests/cost.test.ts`. Expected: FAIL.

- [ ] **Step 2: Implement.** Run `npx tsc --noEmit && npx vitest run`. Expected: all pass.

- [ ] **Step 3: Commit.** Message: "Food cost helpers and API".

### Task 4: Back office: Ingredients tab, recipes with amounts, Food cost report

**Files:**
- Create: `src/screens/ingredients.ts`, `src/screens/foodcost.ts`
- Modify: `src/screens/backoffice.ts` (tab `ingredients` after Menu), `src/screens/menu.ts` (item form recipe editor; extras group form: per extra an `Ingredients` button opening the same line editor), `src/screens/reports.ts` (a `Food cost` section above the Z list), `src/style.css`
- Test: e2e `t-ingredients.cjs` (new); mock `e2e.cjs` gets the new RPCs and tables

**Interfaces:**
- Consumes: Task 3 helpers and api.

- [ ] **Step 1: Write the failing e2e `t-ingredients.cjs`:**
  1. A manager opens Back office → Ingredients and adds Buff mince (1 kg for 120 kr.), Bun (48 pcs for 96 kr.), Cheddar (10 pcs for 25 kr.) and Onion (1 kg for 15 kr.). The list shows each with its unit cost.
  2. A duplicate name shows `an ingredient with that name already exists`.
  3. Menu → edit Classic Burger (85 kr.):
     - add the lines Buff mince 120, Bun 1, Cheddar 1, Onion 20;
     - the cost line reads exactly `Cost 19,20 kr. · price excl. moms 68,00 kr. · margin 72 %`;
     - the free-text box is hidden while lines exist; save.
     - The mock recorded `set_item_recipe` with 4 lines and not `set_item_ingredients`.
  4. Removing all lines shows the free-text box again.
  5. In the extras group, Cheese → Ingredients → Cheddar 1 → saved through `set_modifier_recipe`.
  6. Reports → Food cost for today shows net excl. moms, Food cost, Gross profit and margin, using the mock's `cost_report` answer. A second answer with `missing_lines: 3` shows `3 items sold without a recorded cost`.
  7. Signed in as a cashier: no Ingredients tab, and the till never requests `ingredients`, `item_ingredients` or `cost_report`. Assert on the mock's request log.

  Run: `cd scratchpad && NODE_PATH=$(npm root -g) node e2e.cjs ./t-ingredients.cjs`. Expected: FAIL.

- [ ] **Step 2: Implement.**
  - The recipe editor rows are: ingredient `<select>` (active ingredients, plus the current one even if switched off), amount input, unit label, line cost, and remove ×. An `Add ingredient` button adds a row.
  - The cost line updates as you type.
  - The Ingredients tab is a list plus a form:
    - fields: name; unit select `g`/`kg`/`ml`/`l`/`pcs`; pack size; `Price (excl. moms)`; active;
    - row buttons: Edit and Delete;
    - Delete shows the server's message when refused.
  - Food cost section:
    - from/to date inputs (default today), and Show;
    - totals row, then per-day table, then per-item table sorted by cost;
    - the missing-cost note in the warning style.

  Run vitest, tsc and every e2e scenario. Expected: all pass.

- [ ] **Step 3: Commit.** Message: "Back office: ingredients, recipes with amounts and a Food cost report".

### Task 5: Go-live

- [ ] **Step 1: Screenshots at scale 2:** the Ingredients tab, an item with recipe lines and the cost line, and the Food cost report.
- [ ] **Step 2: Full checks:** DB 14/14, vitest, tsc, every e2e scenario. Then a self-review of the branch.
- [ ] **Step 3: Live change.**
  - Explain the database change in plain words and ask "Apply food cost change?". Apply only after a yes.
  - Then:
    - rename the migration to its live version;
    - compare md5 of `create_sale`, `create_refund`, `with_costs`, `cost_report`, `item_cost`, `modifier_cost`, `refresh_recipe_text`, `save_ingredient` and `set_item_recipe` with the local copies;
    - check that sale hashes are unchanged (0 broken);
    - check grants: anon can execute none of them; authenticated cannot execute `with_costs` or the cost helpers;
    - run the security advisors.
  - Commit, push, and fast-forward main.
