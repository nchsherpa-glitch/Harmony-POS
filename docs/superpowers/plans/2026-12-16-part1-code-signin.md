# Part 1 — Code sign-in and manager-only screens: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Staff sign in by typing only their personal 6-digit code; cashiers land on Sell; Kitchen screen and Back office work only for managers/owners, enforced in the database.

**Architecture:** Each staff row keeps its bcrypt `pin_hash` and gains a hidden `code_lookup` (HMAC-SHA256 of the code with a per-shop secret) so the database can find the person from the code alone. A till-wide throttle replaces the per-person lockout for code sign-in. Back office access becomes "account is owner/manager **and** a manager/owner staff session unlocked the back office on this account in the last 2 hours" (or the shop has no active staff yet = first-time setup), by changing `private.is_store_admin` / `private.is_store_owner`, so every existing back-office function and policy follows without edits.

**Tech Stack:** Postgres (Supabase), pgcrypto (`extensions.hmac`, `crypt`, `gen_random_bytes`, `digest`), Vite + vanilla TS, Vitest, Playwright e2e against the scratchpad mock.

**Spec:** `docs/superpowers/specs/2026-12-16-codes-discounts-giftcards-design.md` (section "1. Code sign-in and access"). Parts 2 and 3 get their own plans after Part 1 is live.

## Global Constraints
- Codes are exactly 6 digits (`^[0-9]{6}$`), unique among the shop's **active** staff; never stored readable; `code_lookup` and `pin_hash` never selectable by `authenticated`.
- Wrong codes: 5 in a row → till paused 1 minute; next 5 → 5 minutes; then 15 minutes each time. Counted per (store, signed-in account). A correct code resets the count and the escalation; escalation also resets after 1 hour without a wrong code.
- Messages (exact): `'a code is 6 numbers'`, `'that code is already taken'`, `'only a manager or the owner can open the back office'`, `'only a manager can use the kitchen screen'`.
- Old name + PIN sign-in only for active staff without a code; after it the person must choose a code before going on. It keeps the per-person 5-minute lockout (`verify_pin` unchanged).
- Manager approvals (refund, close day) keep using `verify_pin(staff, pin)`; a code works there because `pin_hash = crypt(code)`.
- All new functions: `security definer set search_path = ''`, `revoke all … from public, anon`, `grant execute … to authenticated`; every action logged in `audit_log`.
- Read staff only with `STAFF_COLUMNS` (`id, store_id, display_name, role, active`).

## Review Focus
1. **A deactivated person types their old code** → refused as a wrong code; deactivating clears `code_lookup` so the code becomes free. (Task 1 test)
2. **Correct code typed while the till is paused** → still refused with `paused` (no bypass by luck). (Task 1 test)
3. **A cashier session calls `open_back_office` or `set_ticket_status` directly** (devtools) → refused. (Task 2 test)
4. **Back office left open, unlock expired or closed** → back-office calls fail with `not allowed`; the app shows "Back office closed — enter a manager code again" instead of a raw error. (Task 2 test + Task 4 unit test)
5. **Code from another shop / a store the account isn't a member of** → `invalid`, no session, nothing about the other shop revealed. (Task 1 test)

---

### Task 1: Codes in the database (sign-in by code, throttle, old-PIN path, choosing a code)

**Files:**
- Create: `supabase/migrations/20261216120000_code_signin.sql`
- Create: `supabase/tests/70_codes.sql`
- Modify: `supabase/tests/20_sales.sql`, `30_kitchen.sql`, `40_card.sql`, `50_refunds.sql`, `60_zreport.sql` (seed 6-digit codes; sessions via `start_staff_session_by_code`)

**Interfaces:**
- Produces (SQL):
  - `public.staff.code_lookup text` (no select grant); unique index `staff_code_unique on public.staff(store_id, code_lookup) where code_lookup is not null`.
  - `private.store_keys(store_id uuid pk → stores, code_key text not null)`, no grants; `private.code_fingerprint(p_store uuid, p_code text) returns text` = `encode(extensions.hmac(p_code, <key>, 'sha256'),'hex')`, creating the key with `gen_random_bytes(32)` on first use.
  - `private.code_throttle(store_id, user_id, fails int, strikes int, paused_until timestamptz, last_failed_at timestamptz, pk(store_id,user_id))`, no grants.
  - `private.new_staff_session(p_store uuid, p_staff uuid) returns text` — the token logic moved out of `start_staff_session` (12 h, sha256 stored).
  - `public.start_staff_session_by_code(p_store uuid, p_code text) returns table (ok boolean, token text, member_id uuid, member_name text, member_role text, reason text)`; reasons `ok | invalid | paused`. Logs `code_login`, `code_failed`, `till_paused` (details `{minutes}`).
  - `public.start_staff_session(p_staff, p_pin)` now returns reason `use_code` (no PIN check, no session) when that person has a code.
  - `public.staff_without_code(p_store uuid) returns table (id uuid, display_name text)` — active staff with `code_lookup is null`, members only, ordered by name.
  - `public.set_own_code(p_token text, p_code text) returns void` — sets `pin_hash = crypt(code)` and `code_lookup`; resets failed_attempts/locked_until; logs `code_set`.
  - `public.upsert_staff(...)` same signature; `p_pin` is now the 6-digit code: sets both hashes; deactivating (`p_active=false`) sets `code_lookup = null`; reactivating a person with no code leaves them on the old-PIN path.

- [ ] **Step 1: Write `supabase/tests/70_codes.sql`** (fresh store `70000000-…07`, owner account `…e7`, till account `…f7`, second store `70000000-…08` with owner `…e8`). Assertions, as `do` blocks with `t.expect_error` and `if … then raise`:
  - Owner creates Ann cashier `'111111'`, Bo manager `'222222'`; `upsert_staff(…'Cy','cashier','222222')` → error `that code is already taken`; `'1234'` → `a code is 6 numbers`.
  - Superuser: `select code_lookup is not null and pin_hash like '$2%' from staff where display_name='Ann'` true; as `authenticated`: `select code_lookup from public.staff` → `permission denied`.
  - Till: `start_staff_session_by_code(s,'111111')` → ok, member_name `Ann`, role `cashier`, token works in `public.x_report(token)`.
  - Store `…08` owner calling with `p_store = s` and `'111111'` → reason `invalid`, token null.
  - 4 wrong codes then `'111111'` → ok (count reset); then 5 wrong → 5th returns `invalid`, the 6th call with `'111111'` → `paused`; `audit_log` has one `till_paused` with `{"minutes":1}`.
  - Superuser sets `paused_until = now() - interval '1 second'`; 5 wrong again → `paused_until` between now()+4 min and now()+5 min; repeat → ~15 min. Then superuser sets `last_failed_at = now() - interval '61 minutes'`, `paused_until` past; 5 wrong → ~1 min again.
  - Deactivate Ann → `start_staff_session_by_code(s,'111111')` → `invalid`; `upsert_staff` new person Di with `'111111'` → succeeds.
  - Old path: superuser inserts Eve cashier with `pin_hash = crypt('4321', gen_salt('bf'))`, no code. `staff_without_code(s)` lists exactly `Eve`. `start_staff_session(eve,'4321')` → ok; `start_staff_session(bo,'222222')` → reason `use_code`, token null. `set_own_code(eve_token,'222222')` → `that code is already taken`; `'12'` → `a code is 6 numbers`; `'555555'` → ok, then `staff_without_code` empty, `start_staff_session_by_code(s,'555555')` → Eve; `verify_pin(eve,'555555')` ok (approvals still work).
- [ ] **Step 2: Run** `PGHOST=/tmp/harmony-pg bash supabase/tests/run.sh` — expect `FAIL supabase/tests/70_codes.sql` (function does not exist).
- [ ] **Step 3: Write the migration** with everything in Interfaces. Throttle algorithm in `start_staff_session_by_code` (row locked `for update`, created on first use):
  ```
  if paused_until > now() → reason 'paused' (do not look at the code)
  if p_code !~ '^[0-9]{6}$' or not member of p_store or no active staff with code_lookup = fingerprint
       or pin_hash <> crypt(p_code, pin_hash):
     if last_failed_at < now() - 1 hour then strikes := 0
     fails += 1; last_failed_at := now(); log code_failed
     if fails >= 5: fails := 0; strikes += 1;
        paused_until := now() + case strikes when 1 then 1 min when 2 then 5 min else 15 min end; log till_paused
     reason 'invalid'
  else fails := 0; strikes := 0; token := private.new_staff_session(...); log code_login; reason 'ok'
  ```
  Non-members get `invalid` without touching any throttle row of that store. `start_staff_session` keeps its signature, now uses `private.new_staff_session`.
- [ ] **Step 4: Update tests 20–60:** every `upsert_staff` PIN becomes a unique 6-digit code per store (e.g. `'1234'`→`'123400'`, `'9999'`→`'999900'`, `'4444'`→`'444400'`, `'5555'`→`'555500'`, `'1111'`→`'111100'`, `'2222'`→`'222200'`; wrong-PIN cases use `'000000'`); every `start_staff_session(id, pin)` becomes `start_staff_session_by_code(<store>, code)`; manager-PIN arguments to `create_refund`/`close_day` use the new codes. Keep every existing assertion.
- [ ] **Step 5: Run** `run.sh` — expect all `PASS` (10–70).
- [ ] **Step 6: Commit** `git add supabase/ && git commit -m "Code sign-in in the database: hidden code lookup, till pause, old-PIN path"`

### Task 2: Back office and kitchen for managers only (database)

**Files:**
- Modify: `supabase/migrations/20261216120000_code_signin.sql`
- Modify: `supabase/tests/70_codes.sql`, `10_menu.sql` (helper), and any of 20–60 that call back-office functions after staff exist

**Interfaces:**
- Consumes: `private.session_staff(token)` (staff_id, store_id, role, name).
- Produces:
  - `private.back_office_access(store_id, user_id, staff_id, role text, expires_at timestamptz, pk(store_id,user_id))`, no grants.
  - `public.open_back_office(p_token text) returns void` — session role must be manager/owner else `only a manager or the owner can open the back office`; upsert row with `expires_at = now() + 2 hours`; logs `back_office_opened`.
  - `public.close_back_office(p_store uuid) returns void` — deletes the caller's row; logs `back_office_closed` if a row existed.
  - `private.is_store_admin(p_store)` = account role owner/manager **and** (`back_office_access` row for (store, auth.uid()) unexpired **or** no active staff in the store).
  - `private.is_store_owner(p_store)` = account role owner **and** (unexpired row with `role = 'owner'` **or** no active staff).
  - `public.set_ticket_status` refuses session role `cashier` with `only a manager can use the kitchen screen`.
  - Test helper in `10_menu.sql`: `t.unlock(p_store uuid, p_role text) returns void` (superuser-owned, `security definer`) inserting an unexpired row for `auth.uid()`; granted to authenticated.

- [ ] **Step 1: Add tests to `70_codes.sql`:** owner account, no unlock → `save_category(s,…)` → `not allowed`; `open_back_office(ann_token)` → `only a manager or the owner can open the back office`; `open_back_office(bo_token)` → then `save_category` works, `save_settings` → `only the owner can change settings`; `close_back_office(s)` → `save_category` → `not allowed`; superuser sets `expires_at` to the past after reopening → `not allowed`; owner staff (create Ola owner code `'777777'`) opens → `save_settings` works. Till account (role `till`) with Bo's session opens → `save_category` still `not allowed`. Kitchen: `set_ticket_status(ann_token, sale, 'done')` → `only a manager can use the kitchen screen`; with `bo_token` works. First-time: a brand-new store with no staff → owner's `upsert_staff` works without unlock.
- [ ] **Step 2: Run** `run.sh` — expect `FAIL 70_codes.sql`.
- [ ] **Step 3: Implement** the Interfaces in the migration (`create or replace` both private helpers and `set_ticket_status`).
- [ ] **Step 4: Fix earlier tests:** add `t.unlock` to `10_menu.sql`; in 10–60 call `perform t.unlock(<store>, 'owner')` (or `'manager'` for manager accounts) right after the first staff member is created, before further back-office calls; `30_kitchen` ticket moves use a manager session. Keep all assertions.
- [ ] **Step 5: Run** `run.sh` — all PASS.
- [ ] **Step 6: Mutation check** — one at a time, edit the migration, run, confirm a FAIL, restore: (a) drop the `paused_until` check; (b) never escalate past 1 minute; (c) `is_store_admin` ignores the unlock row; (d) `open_back_office` allows cashiers; (e) `set_ticket_status` allows cashiers; (f) deactivate keeps `code_lookup`; (g) `start_staff_session` ignores `use_code`. Record the 7 results in the commit message.
- [ ] **Step 7: Commit** `git commit -m "Back office and kitchen for managers only, enforced in the database"`

### Task 3: App API and rules

**Files:**
- Modify: `src/api.ts`, `src/logic.ts`
- Test: `tests/api.test.ts`, `tests/logic.test.ts`

**Interfaces:**
- Produces:
  - `api.startSessionByCode(storeId: string, code: string): Promise<StaffSession>` → rpc `start_staff_session_by_code {p_store, p_code}`; empty result → `{ok:false, …, reason:'invalid'}`.
  - `api.staffWithoutCode(storeId: string): Promise<{ id: string; display_name: string }[]>` → rpc `staff_without_code {p_store}`.
  - `api.setOwnCode(token: string, code: string): Promise<void>` → rpc `set_own_code {p_token, p_code}`; errors via the existing error mapper (SessionExpired).
  - `api.openBackOffice(token: string): Promise<void>`, `api.closeBackOffice(storeId: string): Promise<void>`.
  - `logic.isValidCode(code: string): boolean` (`/^[0-9]{6}$/`).
  - `logic.codeResultMessage(reason: string): string`: `'paused'` → `'Too many wrong codes. The till is paused for a moment — try again in a minute.'`; `'use_code'` → `'You already have a code. Use it on the first screen.'`; anything else → `'That code is not right. Please try again.'`
  - `logic.backOfficeError(message: string): string` — `/not allowed|only the owner/` → `'Back office closed — enter a manager code again.'` (owner case keeps `'only the owner can change settings'`), else the message unchanged.
- [ ] **Step 1: Write failing tests:** `isValidCode('123456')` true, `'12345'`, `'1234567'`, `'12a456'` false; the three `codeResultMessage` texts; `backOfficeError('not allowed')` → closed text, `backOfficeError('only the owner can change settings')` unchanged, other text unchanged; in `api.test.ts` (existing fake rpc pattern) each new method calls the exact rpc name with the exact params, and `startSessionByCode` returns the first row.
- [ ] **Step 2: Run** `npx vitest run` — new tests FAIL.
- [ ] **Step 3: Implement** in `src/logic.ts` / `src/api.ts`.
- [ ] **Step 4: Run** `npx vitest run` and `npx tsc --noEmit` — all pass (47 + new).
- [ ] **Step 5: Commit** `git commit -m "App: code sign-in and back office API"`

### Task 4: Screens — code pad, first-time path, routing, staff form

**Files:**
- Modify: `src/screens/pin.ts` (export `codeScreen`, drop the name-first flow), `src/main.ts`, `src/screens/staff.ts`, `src/screens/backoffice.ts`, `src/style.css` (only if needed)

**Interfaces:**
- Consumes: Task 3 API/logic.
- Produces: `codeScreen(api, m, nav: PinNav, notice?)` with `PinNav` unchanged (`manageStaff`, `sell`, `kitchen`).

- [ ] **Step 1: Code pad screen** — title "Type your code", 6 dots (`.dots .dot.on`), pad `.pad button[data-k]` (digits, `clear`), auto-sends on the 6th digit, keyboard digits/Backspace work, message `.msg` uses `codeResultMessage`; link `#firsttime` "First time with codes? Use your name and old PIN" shown only when `staffWithoutCode` is non-empty. No active staff at all → existing "No staff yet" card unchanged.
- [ ] **Step 2: First-time path** — names from `staffWithoutCode` (`.name-btn`), then the existing PIN pad (`startStaffSession`; `use_code` handled by `codeResultMessage`), then `#newcode` screen: type a 6-digit code twice (`#code1`, `#code2`, `#savecode`; mismatch → "The two codes are not the same."), `setOwnCode`, then route as below.
- [ ] **Step 3: Routing** — cashier → `nav.sell(r)` directly; manager/owner → existing welcome (Start selling, Kitchen screen, Back office, Done — next person). Cashiers never see Kitchen/Back office.
- [ ] **Step 4: `main.ts`** — `manageStaff: async (who) => { if (who?.token) await api.openBackOffice(who.token) (show error via goToPin(message) on failure); backOffice(…, () => { api.closeBackOffice(m.store_id).catch(()=>{}); goToPin() }) }`; `goToPin` calls `codeScreen`.
- [ ] **Step 5: Staff form** — label `Code (6 numbers)` / `New code (leave empty to keep the current one)`, validation via `isValidCode` with message `A code is 6 numbers.`; back-office errors shown through `backOfficeError` in `staff.ts`, menu, card reader, settings save handlers.
- [ ] **Step 6: Run** `npx tsc --noEmit`, `npx vitest run`, `npx vite build` — all succeed.
- [ ] **Step 7: Commit** `git commit -m "Code sign-in screen: cashiers go straight to selling"`

### Task 5: Browser click-through (scratchpad e2e)

**Files:** `/tmp/claude-0/s/705561036510/scratchpad/e2e.cjs` and scenario scripts (not in Git)

- [ ] **Step 1:** Mock routes `start_staff_session_by_code` (codes map, 5 wrong → `paused`), `staff_without_code`, `set_own_code`, `open_back_office` (refuse cashier), `close_back_office`; existing sign-in helper switches to typing a code.
- [ ] **Step 2:** New scenario `t-codes`: cashier code → lands on sell screen (no welcome); manager code → welcome shows Kitchen and Back office; 5 wrong codes → pause message; first-time path Eve → old PIN → new code twice → sell screen; mismatch message.
- [ ] **Step 3:** Rebuild (`npx vite build --mode test`) and run all scenarios (`t-signin … t-zreport`, `t-codes`) — all PASS.

### Task 6: Go live (only after the owner's OK)

- [ ] **Step 1:** Explain the database change in plain words to the owner; wait for "Apply".
- [ ] **Step 2:** `apply_migration` (name `code_signin`); check `list_migrations` for the live version; rename the file to it; rerun `run.sh` all PASS.
- [ ] **Step 3:** Live checks with `execute_sql`: `code_lookup` not selectable by authenticated (grants), new functions revoked from anon, advisor shows no new warnings beyond the known ones.
- [ ] **Step 4:** Commit + push; give the owner Mac test steps: owner signs in with old name + PIN → chooses a code → Back office works → each staff member does the same → a cashier code lands on Sell → 5 wrong codes pause the till.
