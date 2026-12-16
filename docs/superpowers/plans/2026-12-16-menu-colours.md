# Menu Button Colours Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The owner picks the background colour of the till's menu buttons, per category, with an optional colour for a single item.

**Architecture:**
- Two nullable text columns, `menu_categories.colour` and `menu_items.colour`.
- Two admin-only setter functions, following the `set_item_ingredients` pattern.
- One small TS module (`src/tileColour.ts`) holds the fixed palette and the "which colour does
  this button get" rule.
- The till grid uses it. The back office menu forms show swatches.

**Tech Stack:** Postgres/Supabase (plpgsql, RLS), Vite + vanilla TS, Vitest, Playwright e2e with a mocked Supabase.

**Spec:** `docs/superpowers/specs/2026-12-16-menu-colours-design.md`

## Global Constraints

- Colour keys, exactly: `cobalt` #0047ab white text; `navy` #0b1a33 white; `lime` #b0ff1a black;
  `red` #c62828 white; `orange` #f57c00 black; `green` #2e7d32 white; `purple` #6a1b9a white;
  `grey` #546e7a white.
- Empty (`null`) means "Automatic" on a category and "Same as category" on an item.
- Button colour = item colour, else category colour, else today's automatic shade (`shade-N`, cycling 5).
- Only an owner or manager with the back office unlocked (`private.is_store_admin`) can change a
  colour. Each change is written to `audit_log`.
- Sold-out buttons keep today's grey look. The customer screen, receipts, kitchen screen, category
  tabs and pop-ups are unchanged.
- Database writes go through `security definer` functions with `search_path = ''`. Execute is
  revoked from public and anon and granted to authenticated.
- The menu is read with explicit column lists.
- Never take screenshots or create image files.

## Review Focus

1. **A colour from an older or forged request that isn't in the list:** the database refuses it
   with "unknown colour", and the app never sends one. → Task 1 test.
2. **A category or item from another shop:** "category not found" / "menu item not found", with
   nothing changed. → Task 1 test.
3. **Switching an item back to "Same as category":** the colour is stored as empty, and the
   button follows the category again. → Task 1 and Task 2 tests.
4. **A sold-out item with a custom colour:** it still looks sold out (grey) on the till. → Task 3 e2e.
5. **A cashier, or the till account without the back office unlocked, calling the setter:**
   'not allowed'. → Task 1 test.

---

### Task 1: Database columns and setter functions

**Files:**
- Create: `supabase/migrations/20261216200000_menu_colours.sql`
- Test: `supabase/tests/99b_menu_colours.sql` (run.sh runs `[1-9]*.sql`; each file sets up its own fixtures).

**Interfaces:**
- Produces:
  - `public.set_category_colour(p_store uuid, p_category uuid, p_colour text) returns void`
  - `public.set_item_colour(p_store uuid, p_item uuid, p_colour text) returns void`
  - Columns `menu_categories.colour text null` and `menu_items.colour text null`, with check
    `colour in ('cobalt','navy','lime','red','orange','green','purple','grey')`.
  - Audit actions `category_colour` / `item_colour`, with details `{"colour": <key or null>}`.

- [ ] **Step 1: Write the failing DB test.** Use the existing helpers (`t.unlock`, `t.expect_error`) and a fresh store fixture. Assert:
  - As an unlocked owner, `set_category_colour(store, cat, 'red')` stores 'red'.
  - `set_item_colour(store, item, 'lime')` stores 'lime'.
  - `set_item_colour(store, item, null)` stores null.
  - Both write one audit_log row each, with the right action.
  - `set_category_colour(store, cat, 'pink')` raises 'unknown colour'.
  - An empty string is treated as null.
  - Another store's category or item raises 'category not found' / 'menu item not found'.
  - The till account (not unlocked) raises 'not allowed'.
  - `authenticated` can select `colour` on both tables.
  - `anon` has no execute on either function.
- [ ] **Step 2: Run** `PGHOST=/tmp/harmony-pg bash supabase/tests/run.sh`. Expected: the new file FAILs because the function doesn't exist.
- [ ] **Step 3: Write the migration.**
  - `alter table ... add column colour text check (...)` on both tables.
  - The two functions: check admin first, then `nullif(btrim(p_colour), '')`, then validate
    against the list ('unknown colour'), then `update ... where id = ... and store_id = p_store`,
    raise on not found, then insert into audit.
  - Revoke and grant as in Global Constraints.
- [ ] **Step 4: Run** the DB tests. Expected: all files PASS.
- [ ] **Step 5: Commit** "Menu colours: database columns and setters".

### Task 2: Palette module and API

**Files:**
- Create: `src/tileColour.ts`
- Modify: `src/api.ts`, `src/menuSections.ts`
- Test: `tests/tileColour.test.ts`, `tests/menuSections.test.ts`, `tests/api.test.ts` (if it covers MENU_TABLES)

**Interfaces:**
- Consumes: the Task 1 functions and columns.
- Produces:
  - `export const COLOURS: { key: ColourKey; name: string; hex: string; text: 'white' | 'black' }[]`,
    in the spec's order. Names: Cobalt, Navy, Lime, Red, Orange, Green, Purple, Grey.
  - `export type ColourKey`.
  - `export function isColourKey(v: unknown): v is ColourKey`.
  - `export function tileClass(itemColour: string | null | undefined, catColour: string | null | undefined, shade: number): string`
    returns `tile-<key>` or `shade-<n>`. Unknown keys are ignored.
  - `Category.colour?: string | null` and `MenuItem.colour?: string | null`. MENU_TABLES selects
    `colour` for both tables.
  - `api.saveCategory(storeId, c)` takes an optional `colour?: string | null`. When it isn't
    undefined, call `set_category_colour` after the save.
  - `ItemDraft.colour?: string | null`. `saveItem` calls `set_item_colour` the same way.
  - Each `menuSections` section carries `colour: string | null` (the category's).

- [ ] **Step 1: Write the failing tests.**
  - `tileClass('lime', 'red', 2) === 'tile-lime'`
  - `tileClass(null, 'red', 2) === 'tile-red'`
  - `tileClass(null, null, 3) === 'shade-3'`
  - `tileClass('pink', null, 1) === 'shade-1'`
  - `tileClass(undefined, 'pink', 0) === 'shade-0'`
  - `COLOURS.map(c => c.key)` equals the spec order.
  - Lime and orange have black text; all others white.
  - `menuSections` passes the category colour through (`[ 'red', null ]` for cats with colour 'red' and none).
- [ ] **Step 2: Run** `npx vitest run tests/tileColour.test.ts tests/menuSections.test.ts`. Expected: FAIL because the module isn't found.
- [ ] **Step 3: Implement** the module, the menuSections field, and the API changes.
- [ ] **Step 4: Run** `npx vitest run && npx tsc --noEmit`. Expected: all pass, clean.
- [ ] **Step 5: Commit** "Menu colours: palette rule and API".

### Task 3: Till grid and back-office swatches

**Files:**
- Modify: `src/screens/sell.ts` (line ~122, use `tileClass(i.colour, sec.colour, sec.shade)`),
  `src/screens/menu.ts` (category form and item form), `src/style.css`
- e2e: scratchpad `e2e.cjs` (mock `set_category_colour` / `set_item_colour`, writing
  `colour` into `M.menu_categories` / `M.menu_items`), plus a new `t-colours.cjs`.

**Interfaces:**
- Consumes: `COLOURS`, `tileClass`, and the API from Task 2.
- Produces DOM used by the e2e:
  - A swatch row `.swatches` with `button.swatch[data-colour="<key>"]`. The first button has
    `data-colour=""`, labelled "Automatic" in the category form and "Same as category" in the
    item form. The selected one has class `on` and `aria-pressed="true"`.
  - Each swatch has a `title` and `aria-label` with the colour name. Category form id: `#c-colours`. Item form id: `#i-colours`.

- [ ] **Step 1: Write the failing e2e** `t-colours.cjs`:
  - As owner: open Menu, edit category Burgers, pick Red, save.
    Assert `set_category_colour` was called with 'red'.
  - Edit one item, pick Lime, save.
  - Open the till: the Burgers buttons have class `tile-red`; that item has `tile-lime`.
  - Reopen the item, pick "Same as category", save: that item now has `tile-red`.
  - Mark a red item sold out: its computed background is today's sold-out grey (`rgb(42, 53, 80)`).
  - A category with no colour still shows `shade-N`.
- [ ] **Step 2: Build and run** `cd /home/user/harmony-pos && npx vite build --mode test`, then `cd scratchpad && NODE_PATH=$(npm root -g) node e2e.cjs ./t-colours.cjs`. Expected: FAIL because `#c-colours` isn't found.
- [ ] **Step 3: Implement the swatches and the till change.**
  - Swatches use a shared helper in `menu.ts`:
    `swatchRow(id: string, current: string | null, firstLabel: string): string`
    and `readSwatch(form, id): string | null`.
  - CSS: `body:has(.sell) .menu-panel .item-btn.tile-<key>` sets the background, and the text
    colour for `.item-name` and `.item-price`. Lime and orange get dark text `var(--ink)`.
  - The sold-out rule must still win. Keep it more specific, or put it after the tile rules.
  - Swatches are 36px round buttons with a cobalt ring when selected. Automatic shows a split
    blue swatch.
- [ ] **Step 4: Run** the full e2e (`bash scratchpad/runall.sh`), `npx vitest run` and `npx tsc --noEmit`. Expected: all green.
- [ ] **Step 5: Commit** "Menu colours: swatches in back office, colours on the till".

### Task 4: Go live (needs the owner's OK)

- [ ] Explain the database change in plain words and wait for the owner's OK.
- [ ] Follow the standing live-apply procedure:
  - `apply_migration`, then `git mv` the file to the live version.
  - Compare md5 of both functions, live vs local.
  - Hash check returns 0.
  - Check grants: no anon execute; authenticated can select `colour`.
  - Security advisors: expect exactly 2 new entries (52 total).
- [ ] Commit "Menu colours change is live (migration <version>)". Push the branch, fast-forward main, push.
