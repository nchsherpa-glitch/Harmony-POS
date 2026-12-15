# Harmony POS — Step 1: Sign in, PIN, Staff — Design

## Intent
A shared-till POS for one shop. The owner signs in once on a Mac; staff switch by tapping their
name and entering a PIN. Managers manage staff; only the owner grants email accounts access.

## Goals
1. Email + password sign-in (Supabase Auth). If the account belongs to no store: "Create your store" → `bootstrap_store(p_name)`.
2. PIN screen: pick a staff name, number pad, `verify_pin(p_staff, p_pin)`; show name + role; clear lockout message on `reason = 'locked'`.
3. Staff screen (opens only after a **manager or owner PIN**): list, add, edit staff via `upsert_staff`; blank PIN on edit keeps the old one.
   Owner account also sees "Add an account by email" → `add_member(p_store, p_email, p_role ∈ manager|till)`.

## Non-goals / anti-goals
- No sales, products or settings yet. No sign-up screen (accounts are made in Supabase → Authentication).
- Never read `pin_hash`: staff are read with `select('id, store_id, display_name, role, active')` only.
- Never use or ask for the service_role / secret key. Only the publishable key, in `.env` (git-ignored).

## Constraints found in the backend
- Only one store can ever exist; a second `bootstrap_store` fails with a readable message.
- 5 wrong PINs → locked for 5 minutes; server returns only `locked`.
- `add_member` needs the account to already exist in Supabase Auth.
- Signed-in role comes from `store_members` (owner / manager / till).

## Approaches
- **Vite + plain TypeScript + Capacitor iOS (chosen):** small, fast, runs in a Mac browser; the iOS project runs on Apple Silicon Macs as "Designed for iPad".
- Electron via community Capacitor plugin: true Mac app, but extra, less-maintained tooling.
- React/Next: more machinery than three screens need.

## Look
Cobalt blue (#0047AB) headers/primary text, snow white (#FFFAFA) background, acid lime (#B0FF1A) primary buttons and success.

## Left to the builder
File layout, small UI details, error wording (plain language).
