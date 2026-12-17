# Futuristic look Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give Harmony POS a dark glass look, six "feels instant" patterns, and owner-chosen pictures on the lock screen and behind the till menu.

**Architecture:** CSS theme over the existing vanilla-TS screens; one small helper module `src/fx.ts` (skeletons, cheating bar, optimistic tap, debounce, picture shrinking); pictures in a private Supabase Storage bucket `looks` with their paths and tiny previews in `settings`, written through one owner-only function `set_look`.

**Tech Stack:** Vite + vanilla TS, supabase-js v2 (`storage.from().upload/createSignedUrl/remove`), Vitest, Playwright e2e with the mocked Supabase (`e2e.cjs`), local Postgres tests (`supabase/tests/run.sh`).

**Spec:** `docs/superpowers/specs/2026-12-17-futuristic-look-design.md`

## Global Constraints

- Text contrast ≥ 4.5:1 and touch targets ≥ 44 px everywhere (checked by `t-audit.cjs`), also over any picture.
- `prefers-reduced-motion: reduce` → no shimmer, no fades, no bar animation (bar still shows).
- System fonts only; `font-variant-numeric: tabular-nums` on prices, totals, clock.
- Printing stays black on white (`@media print` overrides the theme).
- Database: explain in plain words and apply live only after the owner says OK. Never the service_role key.
- Pictures: accept `image/jpeg, image/png, image/webp, image/heic` up to 15 MB; upload JPEG ≤ 2400 px wide, quality 0.82 (≤ 3 MB); tiny preview 24 px wide JPEG data URL ≤ 6000 chars.
- Keep existing selectors used by e2e tests (`.tab[data-tab]`, `#back`, `#office`, `.pad`, `.item-btn`, `#manage`, …).
- No screenshots or image files in the repo or scratchpad.

## Review Focus

1. A very bright picture behind the till buttons or PIN pad must not make prices or digits unreadable — Task 5 e2e measures contrast with a white picture.
2. A failed instant tap (database says no / offline) must flip back and say why — Task 6 e2e with a failing mock.
3. Choosing a second picture before the first finished uploading must not save the first or leave both files — Task 5 e2e (only the last chosen file is saved; the other is removed).
4. A picture the Mac can't read (e.g. HEIC in a non-Safari browser, a renamed text file) gives "Can't read this picture — choose a JPEG or PNG." and uploads nothing — Task 5 e2e.
5. Typing fast in Order history search must show only the result for the latest text, never an older one arriving late — Task 7 unit test of `latestOnly`.

---

### Task 1: Storage place and `set_look` (database)

**Files:**
- Create: `supabase/migrations/20261217120000_looks.sql` (renamed to the live version on apply)
- Modify: `supabase/tests/00_stub_supabase.sql` (local stand-in: schema `storage`, tables `buckets(id text pk, name text, public bool, file_size_limit bigint, allowed_mime_types text[])`, `objects(id uuid pk default gen_random_uuid(), bucket_id text, name text, owner uuid, created_at timestamptz default now())` with RLS on, function `storage.foldername(text) returns text[]` = all path parts but the last)
- Modify: `supabase/tests/99d_role_checks.sql` (allowlist `set_look`)
- Create: `supabase/tests/99k_looks.sql`
- Modify: `src/api.ts` (`StoreSettings.lock_bg_path/lock_bg_tiny/menu_bg_path/menu_bg_tiny: string | null`; `getSettings` selects them)

**Interfaces — Produces:**
- Bucket `looks`: private, `file_size_limit` 3145728, `allowed_mime_types` `{image/jpeg}`.
- Helper `private.look_store(p_name text) returns uuid`: first folder as uuid when it matches `^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`, else null; stable, `set search_path=''`, execute granted to authenticated (policies call it).
- Policies on `storage.objects` (to authenticated): `looks_select` using `bucket_id='looks' and private.is_store_member(private.look_store(name))`; `looks_insert` with check `bucket_id='looks' and private.is_store_owner(private.look_store(name))`; `looks_delete` using the same owner check. No update policy.
- `settings` columns `lock_bg_path text`, `lock_bg_tiny text`, `menu_bg_path text`, `menu_bg_tiny text`, check: path and tiny both null or both set.
- `public.set_look(p_store uuid, p_which text, p_path text, p_tiny text) returns void`, security definer: `'not allowed'` (42501) unless `is_store_admin`; `'only the owner can change settings'` unless `is_store_owner`; `'choose lock or menu'`; `'give both the picture and its preview, or neither'`; path must match `^<p_store>/(lock|menu)-[a-z0-9-]{8,64}\.jpg$` with the same `which` → else `'that picture is not in this shop''s folder'`; tiny must match `^data:image/jpeg;base64,[A-Za-z0-9+/=]+$` and be ≤ 6000 chars → else `'the preview picture is too big'`; audit `look` `{which, from, to}`; execute revoked from public/anon, granted to authenticated.

- [ ] **Step 1: Write the failing DB test** `99k_looks.sql`: owner sets lock (row updated, audit row), clears it (both null); manager → `not allowed`/`only the owner…`; wrong which; path in another shop's folder; path `lock-…` used for `menu`; tiny not a data URL; tiny 6001 chars; path without tiny. As authenticated owner: insert into `storage.objects` (`looks`, `<store>/lock-abc12345.jpg`) allowed; same as a till member refused (RLS); select visible to a till member of the store, not to another store's member; `private.look_store('x/y.jpg')` is null.
- [ ] **Step 2:** `PGHOST=/tmp/harmony-pg PGUSER=postgres bash supabase/tests/run.sh` — Expected: 99k FAIL (`set_look` missing).
- [ ] **Step 3:** Write the migration and the stub; add `set_look` to the 99d allowlist; extend `getSettings`.
- [ ] **Step 4:** run.sh — Expected: all PASS (25). `npx tsc --noEmit` clean.
- [ ] **Step 5:** Commit `Pictures: storage place and set_look (not live yet)`.

### Task 2: The glass look

**Files:** `src/style.css` (theme variables and components), `index.html` / customer display entry if it carries colours; e2e `t-look.cjs` (new).

- New variables: `--bg #0b0a09`, `--bg-glow` (ember radial gradient), `--glass rgba(28,25,23,.62)`, `--glass-edge rgba(250,247,242,.12)`, `--text #f5f1ea`, `--text-dim #b9b0a4` (≥ 4.5:1 on glass), `--ember #e0561c` (button text white ≥ 4.5:1 checked), `--glow 0 0 0 1px var(--glass-edge), 0 8px 30px rgba(224,86,28,.25)`. Existing names (`--charcoal`, `--paper`, `--ink`, `--muted`, `--line`, `--tint`, `--card`) are remapped to the dark theme so every screen follows.
- `.card`, `.side`, modals, basket, kitchen tickets: glass (`background: var(--glass); backdrop-filter: blur(18px) saturate(140%)`, edge, 16–20 px radius). Inputs dark with ember focus ring. Primary buttons ember with glow; `.on` states mustard glow.
- Motion: `.fade-in` 180 ms on mounted screens; button press scale .98; all inside `@media (prefers-reduced-motion: no-preference)`.
- `@media print`: white background, black text, no blur, no shadows.

- [ ] **Step 1: Failing e2e** `t-look.cjs`: body background colour luminance < 0.05; `.card` computed `backdrop-filter` contains `blur`; with `page.emulateMedia({ reducedMotion: 'reduce' })` a mounted screen's `.fade-in` has `animation-name` `none`; print media: `.card` background is white.
- [ ] **Step 2:** build + run `t-look.cjs` — Expected: FAIL.
- [ ] **Step 3:** Restyle.
- [ ] **Step 4:** build; `runall.sh` (incl. `t-audit.cjs` contrast/size) and vitest — Expected: all pass.
- [ ] **Step 5:** Commit `Glass look`.

### Task 3: `src/fx.ts` helpers

**Files:** Create `src/fx.ts`, `tests/fx.test.ts`; CSS for `.skel`, `.cheat-bar`.

**Interfaces — Produces:**
- `skeleton(shape: 'lines' | 'table' | 'tiles' | 'form', n?: number): string` — HTML of `.skel` blocks inside `<div class="card skel-card" aria-busy="true" aria-label="Loading">`.
- `cheatProgress(elapsedMs: number, expectedMs: number): number` — 0 at 0, strictly increasing, always < 0.9, ≈ 0.63·0.9 at `expectedMs` (`0.9 * (1 - Math.exp(-elapsed / expected))`).
- `cheatBar(host: HTMLElement, expectedMs = 1500): { done(): void; fail(): void }` — appends `.cheat-bar` (role="progressbar"), animates with `requestAnimationFrame`, `done` → 100 % then removes after 250 ms; `fail` → removes.
- `slowLoad<T>(p: Promise<T>, host = document.body, afterMs = 400): Promise<T>` — shows a top `cheatBar` only if `p` is still pending after `afterMs`.
- `instant<T>(apply: () => void, revert: () => void, call: () => Promise<T>, onError: (msg: string) => void): Promise<T | undefined>` — apply now; on reject revert and `onError(message)`.
- `debounce<A extends unknown[]>(fn: (...a: A) => void, ms: number): (...a: A) => void`
- `latestOnly<A extends unknown[], R>(fn: (...a: A) => Promise<R>): (...a: A) => Promise<R | typeof STALE>` and `export const STALE: unique symbol` — results of older calls resolve to `STALE`.
- `shrinkPicture(file: File, maxW = 2400, quality = 0.82): Promise<Blob>` and `tinyPicture(file: File | Blob, w = 24): Promise<string>` — via `createImageBitmap` + canvas; unreadable → throw `Error("Can't read this picture — choose a JPEG or PNG.")`.

- [ ] **Step 1: Failing unit tests** in `tests/fx.test.ts`: `cheatProgress` (0→0; increasing over 0,100,1000,10000,1e6; all < 0.9; at expected ≈ 0.569 ±0.01); `instant` (applies before call resolves; reverts + onError('nope') on reject; no revert on success); `debounce` with fake timers (3 calls within ms → 1 call with last args); `latestOnly` (first call resolves after second → STALE; second → its value); `skeleton('table', 3)` contains `aria-busy="true"` and 3 `.skel-row`.
- [ ] **Step 2:** `npx vitest run tests/fx.test.ts` — Expected: FAIL (module missing).
- [ ] **Step 3:** Implement `src/fx.ts` + CSS (`.skel` shimmer gradient animation, off for reduced motion).
- [ ] **Step 4:** vitest — Expected: PASS.
- [ ] **Step 5:** Commit `Helpers: skeletons, cheating bar, instant taps, search timing, picture shrinking`.

### Task 4: Skeletons and the cheating bar in the screens

**Files:** the 13 loading placeholders in `discounts, history (2), ingredients, orders (2), pin, receipt, reports (2), sell, settings, staff`; `cardReader`/card payment wait in `sell.ts` (bar while waiting for the reader); Z report close in `zreport.ts`; `slowLoad` around the main load call of each back-office page.

Shapes: history/orders/reports/staff/ingredients/discounts → `table`; sell → `tiles`; settings → `form`; pin, receipt → `lines`.

- [ ] **Step 1: Failing e2e** `t-skeleton.cjs`: with the mock delaying `order_history` and `list_staff` by 800 ms, the History and Staff pages show `[aria-busy=true] .skel-row` and a `.cheat-bar` before the table appears, and no text `Loading` anywhere; a card payment with the mock reader pending shows `.cheat-bar`.
- [ ] **Step 2:** run — Expected: FAIL.
- [ ] **Step 3:** Replace placeholders; wire bars. Add a mock delay option to `e2e.cjs` (`open({ delays: { rpc_name: ms } })`).
- [ ] **Step 4:** build; `runall.sh`; `grep -rn "Loading" src/screens` → only aria labels — Expected: all pass.
- [ ] **Step 5:** Commit `Skeleton screens and moving bars`.

### Task 5: Own pictures — Settings → Look, lock screen, menu background

**Files:** `src/api.ts` (`uploadLook(storeId, which, blob): Promise<string>` → path `<store>/<which>-<uuid>.jpg`, `setLook(storeId, which, path | null, tiny | null)`, `removeLookFile(path)`, `lookUrl(path): Promise<string>` cached 24 h signed URL); `src/screens/settings.ts` (Look box); `src/screens/pin.ts` (lock screen: picture, big clock `#lock-clock` HH:MM + date, PIN pad on glass); `src/screens/sell.ts` (`.menu-bg` layer behind item buttons, dark overlay); `src/looks.ts` (`showPicture(el, tiny, path)`: tiny blurred at once, sharp fades in on load); e2e mock: storage endpoints (`POST /storage/v1/object/looks/*`, `POST /storage/v1/object/sign/looks/*`, `DELETE /storage/v1/object/looks`) in `e2e.cjs`; `t-pictures.cjs`.

Settings → Look box (owner): for each of "Lock screen picture" / "Menu background": preview tile (or "No picture"), `Choose picture` (file input `#look-lock-file` / `#look-menu-file`, accept list from Global Constraints), `Save` (`#look-lock-save`, disabled until upload done), `Remove` (`#look-lock-remove`, confirm "Remove the lock screen picture?"), message area. Choosing → shrink → tiny → upload starts at once with `cheatBar`; choosing again cancels/forgets the previous upload and removes its file; leaving the page with an unsaved upload removes the file. Save → `setLook` then remove the old file.

- [ ] **Step 1: Failing e2e** `t-pictures.cjs` (owner): choose a generated JPEG (made in the test with canvas → `setInputFiles` buffer, no file on disk) → upload request seen before Save is pressed; `.cheat-bar` visible; Save → `set_look` RPC with a `lock-` path and a data-URL tiny; lock screen shows `.lock-bg` with blurred tiny immediately and `#lock-clock`; choose a second picture before saving → only the second path is saved, first removed; a text file renamed `.jpg` → "Can't read this picture — choose a JPEG or PNG." and no upload; menu background with an all-white picture → `.item-btn` text contrast ≥ 4.5:1 (computed from the overlay); Remove → `set_look` with nulls and file removed. Pashi (no owner) has no Look box.
- [ ] **Step 2:** build + run — Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** build; `runall.sh`; vitest; tsc — Expected: all pass.
- [ ] **Step 5:** Commit `Own pictures on the lock screen and behind the menu`.

### Task 6: Instant taps

**Files:** `src/screens/menu.ts` (sold out / show-hide toggles via `instant`), `src/screens/kitchen.ts` (Ready / back via `instant`, ticket moves at once); e2e `t-instant.cjs`.

- [ ] **Step 1: Failing e2e** `t-instant.cjs`: mock delays `set_item_active` and kitchen ready RPC by 1500 ms; tapping sold out flips the badge within 100 ms; tapping Ready moves the ticket within 100 ms; with the mock answering an error, the badge flips back and `.msg.error` shows the message.
- [ ] **Step 2:** run — Expected: FAIL (change waits for the reply).
- [ ] **Step 3:** Implement with `instant`.
- [ ] **Step 4:** build; `runall.sh` — Expected: all pass.
- [ ] **Step 5:** Commit `Instant taps`.

### Task 7: Busy search

**Files:** `src/screens/sell.ts` (`#menu-search` above the buttons: filters items of all categories by name, case- and accent-insensitive; clear button `#menu-search-clear`; `/` focuses it; empty result "No items match"), `src/screens/menu.ts`, `ingredients.ts`, `staff.ts` (`.list-search` instant filters), `src/screens/history.ts` (`#h-order` searches as you type: `debounce` 300 ms + `latestOnly`, `.search-busy` spinner in the box while waiting); helper `matches(text: string, query: string): boolean` in `src/fx.ts` (lowercase + strip accents: "Æble" matches "æb", "Café" matches "cafe").

- [ ] **Step 1: Failing tests:** unit `matches`; e2e `t-search.cjs`: typing "che" on the till shows only items containing it across categories; clear restores; History: typing "1","2" quickly (mock delays first reply) ends showing order #12 only and the spinner disappears.
- [ ] **Step 2:** run — Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** vitest, build, `runall.sh`, tsc — Expected: all pass.
- [ ] **Step 5:** Commit `Search as you type`.

### Finish

- Self-review of the whole branch; fix Critical/Important with a failing test first.
- Ask the owner "Apply pictures" before applying Task 1's migration live (standard live-apply procedure: version/fingerprint pre-check, apply exact text, rename file, local rebuild fingerprint match, grants/definer checks), then merge to main.
