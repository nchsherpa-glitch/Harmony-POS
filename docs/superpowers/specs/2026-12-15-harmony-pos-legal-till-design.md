# Harmony POS — Full Till Design (steps 2–8)

## Intent
Harmony POS becomes the **legal till** for the owner's first shop, a burger takeaway in **Denmark**
(burgers, fries, milkshakes, dips, hotdogs, drinks; eat-in and takeaway). A second shop in **Nepal** follows later.
Built step by step on top of step 1 (sign-in, staff PINs, staff screen), each step tested on the owner's Mac,
checked in Supabase and pushed to GitHub (`nchsherpa-glitch/Harmony-POS`).

## Goals
1. Menu: categories, items, extras (with prices), meal deals with guided choices (burger → side → drink, each with optional surcharge), sold-out toggle.
2. Sell screen: big category tabs and buttons; extras pop-up; meal-deal walkthrough; basket; Eat in / Takeaway tag.
3. Payment: **cash** (tendered + change) and **card via SumUp Solo (Cloud API)**; the card reference is stored on the sale automatically.
4. Order numbers (#1, #2 …) restarting each business day; on-screen receipt with Print.
5. Kitchen screen (same app, "Kitchen" mode on a second device): paid orders appear live; extras in bold; Done → Ready to collect.
6. Refunds/corrections: manager PIN, new linked entries, never edits.
7. Settings (owner only): tax rate, currency, timezone, receipt header/footer, business-day close.
8. End of day (Z report): per business day, totals per payment method, per staff, best-sellers (incl. items inside meals).
9. SAF-T Cash Register export for any date range (owner only).

## Legal constraints (Denmark) — to be confirmed by the owner's accountant before live use
- Finished sales can **never be edited or deleted**, by anyone, enforced in the database (no UPDATE/DELETE grants, triggers that reject changes). Corrections are new entries linked to the original.
- Separate totals per payment method.
- Card terminal integrated: the till starts the payment and receives the payment reference automatically.
- SAF-T Cash Register export available on demand.
- Open: whether sales must be signed with an OCES certificate. The design leaves room for a per-sale signature field; implementing it waits for the accountant's answer.
- Open: cash drawer hardware (law requires a drawer where cash is taken). Not a software step; noted for the owner.

## Money and tax
- Amounts stored as whole **øre** (integers). Currency DKK from settings.
- Menu prices **include tax**. One rate from `settings.tax_rate` (25% for Denmark). VAT on a sale = total × rate / (100 + rate), rounded per sale; shown on receipt.
- Eat in and takeaway are taxed the same in Denmark; the tag is for the kitchen and reports.

## Approaches (chosen: A)
- **A (chosen): server-checked sales.** The app never writes sales tables directly. Postgres functions (security definer, same style as step 1) recalculate every price from the menu, assign order numbers, and record payments. SumUp is called only by the database itself (pgsql-http extension in a locked `private_net` schema), with the SumUp key and merchant code kept in the **Supabase Vault** (typed in by the owner in the dashboard). The till polls; a card payment only counts once SumUp's own transaction record confirms it for the exact amount. *(Changed in step 5, approved by the owner: an Edge Function would have needed the service_role key to record results safely, and SumUp's webhook is not signed.)*
- B: buy a certified Danish till — rejected by the owner (wants own system).
- C: app calls SumUp directly — rejected: the secret key would be inside the app.

## Data (new tables, all with RLS on `store_id`, reads by store members, no direct writes)
- `menu_categories`, `menu_items` (kind: item | meal; price_ore; active), `modifier_groups` + `modifiers` (price_delta_ore), item↔group links,
  `meal_slots` + `meal_slot_options` (item, price_delta_ore). Menu writes via admin-only functions.
- `sales` (store, business_day, order_no, staff_id, kind sale | refund, refers_to, dine eat_in | takeaway, status pending | paid | cancelled, total_ore, vat_ore, times, prev_hash/hash chain for tamper evidence).
  `pending` → `paid` or `cancelled` is the only allowed change; after that the row is frozen.
- `sale_lines` (name/price **snapshots**, qty, parent line for extras and meal components). Frozen once the sale is paid.
- `payments` (method cash | card, amount, tendered, change, sumup checkout id, transaction code, status).
- `kitchen_tickets` (sale_id, status new | done | collected) — kept apart so sales stay frozen.
- All important actions also go to the existing `audit_log`.

## Staff identity on sales
Step 1's `verify_pin` only answers yes/no. For a legal till, sales must carry a staff member the server trusts:
a new `start_staff_session(p_staff, p_pin)` returns a short-lived token (stored hashed); `create_sale` and the
other sale functions require it. Refunds additionally require a manager PIN checked inside the function.

## Steps
2. Menu + manager menu screens. 3. Sell screen + cash + permanent sales + order numbers + receipt.
4. Kitchen screen (Supabase Realtime). 5. SumUp card payments (Virtual Solo / sandbox first).
6. Refunds and corrections. 7. Settings + end-of-day report. 8. SAF-T export.
Each database change is shown to the owner in plain words and applied only after their OK.

## Non-goals (for now)
Working offline; MobilePay; the Nepal shop (needs: second store — today's database allows one store only —
13% VAT, and possibly IRD approval and a server located in Nepal); stock counts; online ordering.

## Anti-goals
- Anything that can change or remove a finished sale.
- Any secret key (Supabase secret/service_role, SumUp key) in the app or in Git, or pasted into chat.
- Prices or totals that the till decides instead of the server.

## Left to the builder
Screen layouts within the colours (cobalt #0047AB, snow #FFFAFA, acid lime #B0FF1A), error wording (plain language),
exact SQL, file layout following step 1 (`src/api.ts` is the only file that talks to Supabase).
