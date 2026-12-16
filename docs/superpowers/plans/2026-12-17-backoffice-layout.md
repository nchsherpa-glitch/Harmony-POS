# Back office layout Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the back office's single row of tabs with a grouped left-side menu, give Roles its own page, widen the pages and split Settings into boxes.

**Architecture:** A pure function `officeNav` (new `src/office.ts`) decides which groups and pages a person sees; `src/screens/backoffice.ts` renders it as a side menu. CSS-only widening. No database change.

**Tech Stack:** Vite + vanilla TypeScript, Vitest, Playwright e2e against the mocked Supabase in the scratchpad (`e2e.cjs`, `runall.sh`).

**Spec:** `docs/superpowers/specs/2026-12-17-backoffice-layout-design.md`

## Global Constraints

- No database change; same permission rules (`can(perms, key)`; Settings and Roles owner only: `m.role === 'owner' && (who === null || who.member_role === 'owner')`).
- Charcoal & Ember palette variables only (`--charcoal`, `--ember`, `--mustard`, `--tint`, `--line`, `--muted`, `--paper`, `--ink`); text contrast ≥ 4.5:1, touch targets ≥ 44 px (the e2e `t-audit.cjs` checks both).
- Keep the selectors the e2e tests use: container `.tabs`, buttons `.tab[data-tab=…]`, `#back`, `#office`.
- Do not create screenshots or image files.

## Review Focus

1. Leaving Roles with unsaved ticks via any side-menu button or "Back to till" must still ask "Leave without saving the role changes?" — pinned in Task 2's e2e.
2. A person with only one ticked page (e.g. History) sees one group with one button, no empty group headings — pinned in Task 1 unit test and Task 2's `t-roles.cjs`.
3. A manager (not owner) must not see Roles or Settings — Task 1 unit test + `t-roles-grid.cjs`.
4. First-time setup (`who === null`): only Staff and Roles clickable — Task 1 unit test (`enabled` flag).
5. Narrow window (< 760 px): menu stacks above the page, nothing overflows sideways — Task 2 e2e at 700 px width checks `document.documentElement.scrollWidth <= 700`.

---

### Task 1: `officeNav` — who sees which groups

**Files:**
- Create: `src/office.ts`
- Test: `tests/office.test.ts`

**Interfaces:**
- Produces:
  ```ts
  export type OfficeTab = 'reports' | 'history' | 'menu' | 'ingredients' | 'discounts' | 'giftcards' | 'staff' | 'roles' | 'card' | 'settings'
  export interface NavItem { tab: OfficeTab; label: string; enabled: boolean }
  export interface NavGroup { title: string; items: NavItem[] }
  export function officeNav(perms: readonly string[] | null, isOwner: boolean): NavGroup[]
  ```
  `perms === null` means first-time setup (no staff yet). Groups/labels/perms, in order:
  - Sales: Reports (`bo_reports`), Order history (`bo_history`)
  - Menu: Menu items (`bo_menu`), Ingredients (`bo_ingredients`), Discounts (`bo_discounts`), Gift cards (`bo_giftcards`)
  - Team: Staff (`bo_staff`), Roles (owner only)
  - Shop: Card reader (`bo_card`), Settings (owner only)
  Visible: owner-only items when `isOwner`; others when `perms === null` or `can(perms, perm)`. Empty groups dropped. `enabled` is false only when `perms === null` and the tab is not `staff` or `roles`.

- [ ] **Step 1: Write the failing tests** — `tests/office.test.ts`:
  - all perms + owner → titles `['Sales','Menu','Team','Shop']`, tabs in order `reports,history,menu,ingredients,discounts,giftcards,staff,roles,card,settings`, labels include `'Order history'` and `'Menu items'`.
  - `['bo_history']`, not owner → `[{ title: 'Sales', items: [{ tab: 'history', label: 'Order history', enabled: true }] }]`.
  - manager with every `bo_*` perm, not owner → no `roles`, no `settings`; Team = `[staff]`, Shop = `[card]`.
  - `null`, owner → every item visible; `enabled` true only for `staff` and `roles`.
- [ ] **Step 2:** `npx vitest run tests/office.test.ts` — Expected: FAIL (module not found).
- [ ] **Step 3:** Implement `officeNav` in `src/office.ts` using `can` from `src/perms.ts`.
- [ ] **Step 4:** `npx vitest run tests/office.test.ts` — Expected: PASS.
- [ ] **Step 5:** Commit `Back office: grouped page list`.

### Task 2: Side menu, Roles page, wider pages

**Files:**
- Modify: `src/screens/backoffice.ts` (render `officeNav`; `OfficeTab` re-exported from `src/office.ts`; new `roles` tab mounts `rolesSection` into `#office`)
- Modify: `src/screens/staff.ts` (remove the `#roles-slot` and `rolesSection` call)
- Modify: `src/style.css` (`.office`, `.side`, `.side-group`, wide main, narrow-window stacking)
- Modify e2e (scratchpad): `t-roles-grid.cjs` (click `[data-tab=roles]` before `#roles table`; manager: `[data-tab=roles]` count 0), `t-roles.cjs` (expect `['Order history']`), new `t-office.cjs`

**Interfaces:**
- Consumes: `officeNav`, `OfficeTab`, `NavGroup` from Task 1; `rolesSection(el, api, m, onChange)` and `rolesUnsaved()` from `src/screens/roles.ts`.
- Produces DOM: `<div class="office"><nav class="tabs side">` with shop name `.side-shop`, per group `<div class="side-group"><div class="side-title">Sales</div>…<button class="tab [on]" data-tab="…">`, then `<button class="link" id="back">← Back to till</button>`; content `<div id="office" class="office-main">`.
- CSS: `body:has(.office) main { max-width: 1240px; }`; `.office { display: grid; grid-template-columns: 220px 1fr; gap: 28px; align-items: start }`; side buttons full-width, left-aligned, `.on` = mustard; `@media (max-width: 760px)` single column. Remove the old `.tabs` flex row rule.

- [ ] **Step 1: Write the failing e2e** `t-office.cjs` (owner with all perms): group titles in order Sales, Menu, Team, Shop; clicking `[data-tab=roles]` shows `#roles table`; ticking a box then clicking `[data-tab=menu]` raises the leave dialog (dismiss → still on Roles); `#back` returns to the PIN pad; at viewport 700 px wide `scrollWidth <= 700`. Update `t-roles-grid.cjs` and `t-roles.cjs` as listed.
- [ ] **Step 2:** build (`npx vite build --mode test`), run those three tests — Expected: FAIL (no `.side-title`, no roles tab).
- [ ] **Step 3:** Implement backoffice.ts / staff.ts / style.css.
- [ ] **Step 4:** Rebuild; run the three, then `runall.sh` — Expected: all pass (incl. `t-audit.cjs`). `npx vitest run`, `npx tsc --noEmit` clean.
- [ ] **Step 5:** Commit `Back office: side menu, Roles page, wider pages`.

### Task 3: Settings in three boxes, readable form width

**Files:**
- Modify: `src/screens/settings.ts`, `src/screens/cardReader.ts` (wrap in `.form-page`), `src/style.css` (`.form-page { max-width: 760px }`, `.stack > * + * { margin-top: 24px }`)
- Test: extend `t-online.cjs` or `t-office.cjs`

- [ ] **Step 1: Write the failing e2e:** in `t-office.cjs`, Settings shows three `.card` boxes with `h2` texts `Receipt and shop details`, `Tax and business day`, `Online orders`; `#save`, `#s-msg`, `#s-slot-save` still work (existing `t-online.cjs` / settings tests cover saving).
- [ ] **Step 2:** Run — Expected: FAIL.
- [ ] **Step 3:** Split the settings markup into three cards inside `<div class="form-page stack">` with an `<h1>Settings</h1>` above; the main Save button sits in the second box (it saves both boxes' fields, as today) with a hint "Saves shop details, tax and day end."; Card reader wrapped in `.form-page`.
- [ ] **Step 4:** Rebuild; `runall.sh`, vitest, tsc — Expected: all green.
- [ ] **Step 5:** Commit `Back office: Settings in three boxes`.
