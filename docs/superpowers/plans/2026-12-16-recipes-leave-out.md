# Recipes, Leave Out and Right-Hand Order Panel Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Recipes per menu item. Free "No onion" leave-outs at the till that reach the kitchen, receipt, refunds and customer screen. Recipes on the customer screen. The till's order panel on the right.

**Architecture:**
- Leave-outs are new zero-price child lines (`line_type 'remove'`) that `create_sale` makes from a `remove` list, checked against the item's recipe. Everything that already handles lines under an item (refunds, receipts, kitchen tickets) carries them.
- The recipe is the existing `menu_items.ingredients` text, read as one ingredient per line (commas also split).

**Tech Stack:** Postgres (Supabase) plpgsql, Vite + TypeScript, Vitest, Playwright e2e against the scratchpad mock.

**Spec:** `docs/superpowers/specs/2026-12-16-recipes-leave-out-design.md`

## Global Constraints

- **Database change:** one migration file, `supabase/migrations/20261216150000_recipes.sql`. It is applied live only after the owner says "Apply recipes change".
- **Recipe parsing** must match exactly in SQL and TS:
  - split on newline or comma; trim; drop empty pieces;
  - duplicates count once, ignoring case, keeping the first spelling;
  - order as written.
- **Leave-out rules:** at most 20 per item or choice; the name must be in that item's recipe (case-insensitive); never the same one twice.
- **Leave-out error messages (exact):**
  - `that ingredient is not in the recipe any more`
  - `the same ingredient was left out twice`
  - `at most 20 ingredients can be left out`
- **Leave-out lines:** `line_type 'remove'`; `name` is the recipe's spelling; `qty` is the parent's qty; unit and total price 0; they come right after the parent's extras.
- **Wording (exact):** kitchen `NO <ingredient>`; till, receipt, refunds and customer screen `No <ingredient>`; the Back office label `Recipe (one ingredient per line, shown to guests and the kitchen)`.
- **Reports:** `remove` lines never appear in the report's `items` list, and nothing changes in money totals.
- **Unchanged rules:** all earlier rules in this repo still hold: integer øre; security definer with `search_path=''`; no anon grants; customer screen privacy; the till's ids and classes.

## Review Focus

1. **The same burger twice, once with "No onion" and once without.** It must stay two basket lines, not bump the quantity (Task 3 e2e).
2. **The recipe changed between ringing up and paying** (onion removed from the recipe). Payment fails with the plain message and the basket stays (Task 1 DB test; the till shows the message through its existing error path).
3. **Partly refunding a burger with leave-outs.** The refund copies the `remove` lines at the refunded qty (Task 1 DB test).
4. **A meal-deal burger with a leave-out.** The `remove` line sits under the choice line, not the meal (Task 1 DB test, Task 3 e2e).
5. **A recipe written with commas on one line.** It gives the same chips as one per line (Task 2 test).

---

### Task 1: Database: leave-out lines

**Files:**
- Create: `supabase/migrations/20261216150000_recipes.sql`
- Test: `supabase/tests/96_recipes.sql` (style of `95_giftcards.sql`)

**Interfaces:**
- Produces:
  - `private.recipe_list(p_text text) returns text[]` (parse rule above).
  - `private.remove_lines(p_store uuid, p_item uuid, p_remove jsonb, p_parent int, p_start int, p_qty int) returns jsonb`: the same shape as `private.extras_lines`.
  - `create_sale` lines accept `"remove": [text]` on food lines and on each `choices[]` entry.
  - `sale_lines_line_type_check` gains `'remove'`.
  - `private.period_report` `items` excludes `'remove'`.

- [ ] **Step 1: Write the failing tests in `96_recipes.sql`.**
  - **Setup:** own store. Item Burger 8500 with recipe `E'Smashed buff patty\nCheddar\nPickles\nOnion'`. Item Fries with recipe `'Potato, Salt, salt'`. A meal with a Burger slot.
  - **Parsing:**
    - `private.recipe_list(E' A \n\nB, b ,C')` = `{A,B,C}`.
    - `private.recipe_list('')` = `{}`.
  - **Selling:**
    - A sale with `{"item_id":burger,"qty":2,"remove":["onion","Pickles"]}` creates lines 1 item, 2 remove `Onion` qty 2 price 0, and 3 remove `Pickles` qty 2, with `parent_line_no` 1. The total is 17000.
    - Extras plus remove: the extras come first, then the removes.
    - `"remove":["Bacon"]` raises `that ingredient is not in the recipe any more`.
    - `["Onion","onion"]` raises `the same ingredient was left out twice`.
    - 21 names raise `at most 20 ingredients can be left out`.
    - Fries `"remove":["salt"]` works and its line name is `Salt`.
    - A meal with choice `{"slot_id":…, "item_id":burger, "remove":["Onion"]}` puts the remove line's parent on the choice line.
  - **Refunds:** a sale of 2 burgers with remove Onion is paid cash, then 1 is refunded. The refund has a `remove` line `Onion` qty 1 under the refunded item. Its total is 8500.
  - **Reports:** `period_report` items for the store contain no `line_type 'remove'`, and the Burger qty is right.

  Run `PGHOST=/tmp/harmony-pg bash supabase/tests/run.sh`. Expected: 96 FAILS (function `recipe_list` missing).

- [ ] **Step 2: Write the migration.**
  - Constraint swap as in giftcards section 1.
  - `recipe_list` (sql, immutable). It splits with `regexp_split_to_table(coalesce(p_text,''), '[\n,]') with ordinality`, trims, drops empties, keeps the first spelling per `lower()`, and orders by position.
  - `remove_lines` (plpgsql, stable, security definer):
    - reads the item's `ingredients` in `p_store`;
    - checks the list is a JSON array of strings with at most 20 entries;
    - matches each name case-insensitively and rejects duplicates;
    - outputs lines numbered `p_start+1…`.
  - `create_sale`: copy the live body from `20261216090241_giftcards.sql` section 5 exactly. Change only two places:
    1. After each `extras_lines` call, add `v_extra := private.remove_lines(v_store, <item id>, <line or choice>->'remove', <parent>, n, v_qty); v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);`. For a food item the parent is `v_parent`; for a choice it is the choice's line `n` captured before its extras.
    2. Meal lines (not their choices) refuse `remove` with `leave-outs go on the items inside a meal`.
  - `period_report`: copy from the giftcards migration section 11 exactly. Change only the items filter to `l.line_type not in ('giftcard','remove')`.
  - Revoke `recipe_list` and `remove_lines` from public, anon and authenticated. Re-grant `create_sale` as before.

  Run the DB tests. Expected: 12 PASS (11 SQL files + race).

- [ ] **Step 3: Commit.** Message: "Database: recipes and leave-out lines".

### Task 2: App logic: recipes and leave-outs everywhere lines are shown

**Files:**
- Create: `src/recipe.ts`, `tests/recipe.test.ts`
- Modify: `src/basket.ts`, `src/api.ts` (types), `src/kitchen.ts`, `src/refund.ts`, `src/screens/receipt.ts`
- Test: `tests/basket.test.ts`, `tests/kitchen.test.ts`, `tests/refund.test.ts`, `tests/receipt.test.ts`

**Interfaces:**
- Produces:
  - `recipeList(text: string | null | undefined): string[]` (same rule as SQL).
  - `BasketLine.remove: string[]` and `BasketChoice.remove: string[]` (always present, `[]` when none).
  - `describeLine` details: the extras, then `No <x>` for each remove. For a meal choice the remove goes in the same detail string: `Burger: Classic + Cheese · No onion`.
  - `toSalePayload` sends `remove` on food lines and choices.
  - `SaleLine.line_type` gains `'remove'`.
  - `kitchenRows`: a `remove` line gives `{ kind: 'remove', text: 'NO <name>' }`.
  - `refundable` details give `No <name>` for remove children.
  - The receipt label for remove is `No <name>`.

- [ ] **Step 1: Write the failing tests.**
  - `recipeList(' A \n\nB, b ,C')` → `['A','B','C']`; `recipeList('')` and `recipeList(null)` → `[]`.
  - basket: `describeLine` of a burger with extras `['cheese']` and remove `['Onion']` → details `['+ Cheese','No Onion']`. `toSalePayload` contains `remove: ['Onion']`. A meal choice with remove → `Burger: Classic + Cheese · No Onion`.
  - kitchen: lines item + remove child → rows include `{ depth: 1, kind: 'remove', text: 'NO Onion' }`.
  - refund: a remove child shows in details as `No Onion`.
  - receipt: a remove line is labelled `No Onion`.

  Run `npx vitest run`. Expected: the new tests FAIL.

- [ ] **Step 2: Implement.** Every existing `BasketLine` and `BasketChoice` literal in `src` and `tests` gains `remove: []`. Run `npx tsc --noEmit` and `npx vitest run`. Expected: clean, all pass.

- [ ] **Step 3: Commit.** Message: "Leave-outs shown in the basket, kitchen, refunds and receipt".

### Task 3: Till: Leave out in the pop-up, recipe in Back office, order panel on the right

**Files:**
- Modify: `src/screens/sell.ts`, `src/screens/menu.ts`, `src/style.css`, `src/screens/kitchen.ts` (red style for kind `remove`)
- Test: e2e `t-recipe.cjs` (new), `t-layout.cjs` (panel side), the mock `e2e.cjs` (create_sale `remove` → `remove` lines)

**Interfaces:**
- Consumes: `recipeList`, `BasketLine.remove` (Task 2).

- [ ] **Step 1: Write the failing e2e test `t-recipe.cjs`.**
  1. The owner sets the Burger recipe in Back office → Menu using the textarea labelled exactly as in the constraints.
  2. At the till, tap the Burger. The pop-up shows `.leave-out` with chips `[data-rm="Onion"]` reading `No Onion`.
  3. Choose Cheese and No Onion, then Add. The basket shows `+ Cheese` and `No Onion`.
  4. Tap the Burger again without leaving anything out. There are now 2 basket lines.
  5. A meal's burger step shows the same chips.
  6. Pay cash. The receipt shows `No Onion`. The mock's recorded sale has a `remove` line under the item.
  7. The kitchen ticket shows `NO Onion` in a `.k-remove` element.
  8. An item with a recipe but no extras group still opens the pop-up.

  Also update `t-layout.cjs`: `.menu-panel` comes first in the DOM, and `.order-panel` sits to the right of the menu. Record this as a ruling: the owner asked for it.

  Run both. Expected: FAIL.

- [ ] **Step 2: Implement.**
  - `pickItem` opens the pop-up when the item has extras groups or a recipe.
  - `extrasModal` adds a `<div class="leave-out"><h3>Leave out</h3>chips</div>` section. Its callback becomes `done(extras, remove)`.
  - `add()` compares `[item_id, extras, remove, choices]` when merging lines.
  - The meal wizard's step for a chosen item shows the chips for that item.
  - menu.ts: the label text changes.
  - Kitchen: `.k-remove` is red and bold.
  - Layout: `.menu-panel` comes before `.order-panel` in the DOM, with grid `1fr 360px`. The order panel's border moves to its left side.

  Run all e2e. Expected: every scenario passes.

- [ ] **Step 3: Commit.** Message: "Till: leave out ingredients, recipes in the back office, order panel on the right".

### Task 4: Customer screen: recipes

**Files:**
- Modify: `src/display.ts`, `src/screens/customer.ts`, `src/screens/sell.ts`, `src/style.css`
- Test: `tests/display.test.ts`, `tests/customer.test.ts`, `t-display.cjs`

**Interfaces:**
- Produces:
  - `DisplayLine.recipe: string`: the item's `recipeList` joined with ` · `, or `''` for meals and gift cards.
  - The welcome view gains `menu: { name: string; price_ore: number; recipe: string }[]`.
  - `welcomeView(shop, footer, menu = [])`.
  - `guestMenu(menu: Menu, catIds: string[]): { name; price_ore; recipe }[]`: active items with a recipe, in the given category order then item order, at most 12.

- [ ] **Step 1: Write the failing tests.**
  - `buildView` order line has `recipe: 'Smashed buff patty · Cheddar · Pickles · Onion'`.
  - `guestMenu` skips items without a recipe and inactive items, keeps the order, and caps at 12.
  - `customerHtml(welcome with menu)` contains each name, price and recipe.
  - `customerHtml(order)` contains the recipe in `.cust-recipe`.
  - `t-display.cjs`: with a recipe on the burger, the customer order shows it, and Welcome lists the burger with its recipe.

  Run. Expected: FAIL.

- [ ] **Step 2: Implement.** The till builds `guestMenu` once per menu load and passes it to every `welcomeView`. Run vitest, tsc and all e2e. Expected: all pass.

- [ ] **Step 3: Commit.** Message: "Customer screen: recipes".

### Task 5: Go-live

- [ ] **Step 1: Screenshots** (scale 2): the till pop-up with Leave out, the till with the order on the right, a kitchen ticket with NO Onion, and the customer screen order and welcome with recipes.
- [ ] **Step 2: Full checks:** DB 12/12, vitest, tsc, e2e. Then a self-review of the branch.
- [ ] **Step 3: Live change.**
  - Explain the database change in plain words and ask "Apply recipes change?". Apply only after a yes.
  - Then: rename the migration to its live version; compare md5 of `create_sale`, `period_report`, `remove_lines` and `recipe_list` with the local copies; check live hashes and grants; run the advisors.
  - Commit, push, and fast-forward main.
