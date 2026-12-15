# Harmony POS Step 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Sign-in + create store, staff PIN screen, PIN-gated staff manager screen, wrapped with Capacitor.
**Architecture:** Vite + vanilla TypeScript single-page app. `src/config.ts` reads env; `src/api.ts` is the only file that talks to Supabase; `src/logic.ts` holds pure rules (testable); `src/screens/*.ts` render DOM.
**Tech Stack:** Vite, TypeScript, @supabase/supabase-js v2, Vitest, @capacitor/core + @capacitor/ios.
**Spec:** docs/superpowers/specs/2026-12-15-step1-signin-pin-staff-design.md

## Global Constraints
- Supabase URL `https://dufebiwvpnubkzsmxtxn.supabase.co`; key from `VITE_SUPABASE_PUBLISHABLE_KEY` in `.env` (git-ignored).
- Refuse to start if the key looks secret (`sb_secret_` prefix or a JWT whose payload role is `service_role`).
- Staff reads: `.select('id, store_id, display_name, role, active')` exactly. Never `*`, never `pin_hash`.
- Colours: cobalt #0047AB, snow #FFFAFA, acid lime #B0FF1A.
- Commit after each working task, with attribution lines.

## Review Focus
- Wrong PIN vs locked staff → different plain messages ("Wrong PIN" / "Locked for a few minutes"). Test in Task 2.
- PIN entry of letters or <4 / >6 digits → rejected before calling server. Test in Task 2.
- Cashier PIN trying to open staff screen → refused. Test in Task 2 (`canManageStaff`).
- Editing staff with blank PIN → sends `p_pin: null` (keeps old PIN). Test in Task 2 (`staffPayload`).
- Second person trying "Create your store" → shows server message, not a crash. Manual check Task 3.

---

### Task 1: Scaffold, config guard, theme
**Files:** Create `package.json`, `index.html`, `vite.config.ts`, `src/config.ts`, `src/style.css`, `.env.example`, `tests/config.test.ts`
**Produces:** `readConfig(env: Record<string,string|undefined>): { url: string; key: string }` — throws Error with plain message when key missing or secret.
- [ ] Tests: missing key throws /publishable key/; `sb_secret_x` throws /secret/; JWT with role service_role throws /secret/; `sb_publishable_x` returns it.
- [ ] Implement, run `npx vitest run` → PASS, `npm run build` → OK. Commit.

### Task 2: Pure rules + API layer
**Files:** Create `src/logic.ts`, `src/api.ts`, `tests/logic.test.ts`, `tests/api.test.ts`
**Produces (logic):** `isValidPin(pin: string): boolean` (4–6 digits); `pinResultMessage(reason: string): string`; `canManageStaff(staffRole: string): boolean` (manager|owner); `staffPayload(storeId, form:{id?:string;name:string;role:string;pin:string;active:boolean})` → upsert_staff args with `p_pin` null when blank.
**Produces (api):** `STAFF_COLUMNS = 'id, store_id, display_name, role, active'`; `signIn(email,pw)`, `signOut()`, `getMembership(): Promise<{store_id,role,store_name}|null>`, `createStore(name): Promise<string>`, `listStaff(storeId): Promise<Staff[]>`, `verifyPin(staffId,pin): Promise<{ok,member_id,member_name,member_role,reason}>`, `saveStaff(args)`, `addMember(storeId,email,role)`; errors re-thrown as `Error(plainMessage)`.
- [ ] Tests: each Review Focus rule; `listStaff` calls `select` with exactly STAFF_COLUMNS (fake client).
- [ ] Implement, tests PASS. Commit.

### Task 3: Sign-in + Create your store screens
**Files:** `src/main.ts`, `src/screens/signin.ts`, `src/screens/createStore.ts`
- [ ] Sign-in form → `signIn` → `getMembership` → null ⇒ Create store screen (`createStore`) else PIN screen. Errors shown in a red message box.
- [ ] `npm run build` OK; Playwright smoke: sign-in form renders. Commit.

### Task 4: PIN screen
**Files:** `src/screens/pin.ts`
- [ ] Name buttons from `listStaff` (active only), number pad, masked dots; on OK shows "Welcome, NAME — ROLE" in lime card; locked message; "Manage staff" button (needs a manager/owner PIN result). Build + smoke. Commit.

### Task 5: Staff manager screen
**Files:** `src/screens/staff.ts`
- [ ] Only reachable after `canManageStaff(role)`. Table of all staff; Add/Edit form (name, role, PIN, active) → `saveStaff`. Owner role option only for owner account. Owner account sees "Add account by email" (manager|till) → `addMember`. Build + smoke. Commit.

### Task 6: Capacitor + README
**Files:** `capacitor.config.ts`, `README.md`
- [ ] Add Capacitor (appId `com.harmonypos.app`, webDir `dist`), add iOS platform; README: plain-language Mac test steps (browser + Xcode "My Mac (Designed for iPad)"). Commit.
