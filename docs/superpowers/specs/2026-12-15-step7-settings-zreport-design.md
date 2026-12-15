# Step 7 — Owner settings and end-of-day (Z) report

## Intent
Harmony POS is the legal Danish till for the owner's burger shop. This step adds:
1. **Owner settings**: what prints on receipts (shop name, address, CVR, phone, footer) and how the shop's day works (tax rate, day close).
2. **End of day**: a preview (X report) any time, and a **Z report** that closes the period: numbered, frozen, chained, printable,
   with a **cash count**, money **to bank**, and the **opening cash** for the next period.

Why: the accountant and Skattestyrelsen need one fixed, numbered summary per day that cannot be altered; the owner needs to see
how the day went and whether the drawer is right.

## Decided with the owner
- Cash is counted at close. Expected cash = opening cash + cash sales − cash refunds.
- The closer types **counted** and **to bank**. **Opening cash for the next period = counted − to bank** (carried automatically).
- A difference (short **or** over) needs a written **reason** before the day can close. *(Owner asked for short; "over" too is my call: extra cash also means a mistake.)*
- Approach **A**: the database computes the whole report at close and **saves the finished result** (frozen, numbered, in a hash chain).
  A reprint shows exactly what was saved. Rejected: B (save only the close + count and recompute on every view — a reprint could change);
  computing totals in the app (the till is never trusted with figures).
- Each Z covers **everything since the previous Z** (not a calendar day): nothing can fall between two reports.

## Goals
- Settings page (Back office → **Settings**), **owner only**:
  - shop name, address (multi-line), CVR (8 digits), phone, receipt footer — printed on every receipt and on X/Z reports.
  - tax rate and business-day close time — can only be changed when the till is "closed": no sales since the last Z
    (otherwise a day would be split or mixed). The page explains this and disables the two fields while sales are open.
  - currency and time zone shown read-only (DKK, Europe/Copenhagen).
  - every save is logged (who, what changed from → to).
- Direct writes to the settings table are removed; saving only through an owner-only function.
- **End of day** screen, reachable from the till ("End of day" link next to "Orders & refunds") and from Back office (**Reports** tab):
  - **X report** (preview): same figures as a Z, not saved, can be viewed any number of times; viewing is logged.
  - **Close day (Z)**: needs a manager or owner PIN (same pattern as refunds; wrong PINs count towards lockout).
    Refused while any order is still pending (waiting for payment or an open card payment) — the screen lists them.
  - Inputs: counted cash, to bank, reason (required when difference ≠ 0), and — only for the very first Z — starting cash.
  - Rules: amounts ≥ 0, to bank ≤ counted, at most 1 000 000 kr.
  - Allowed with zero sales (e.g. a day the shop stayed closed but cash went to the bank).
- Z report content (all from paid/cancelled sales with chain_seq in the period, money in øre, shown in Danish format):
  - header: shop name, address, CVR; "Z-RAPPORT Z<n>"; period from → to (date and time); printed time; closed by (staff) and approved by (manager).
  - sales: count and total; refunds: count and total; **net** = sales − refunds.
  - VAT: per rate, on sales, on refunds, net (amount ex VAT too).
  - per payment method: cash in / out, card in / out, net per method.
  - eat-in vs takeaway (net).
  - per staff member: sales count and total, refunds count and total.
  - items sold: every item, meal, meal choice and extra with net quantity (sold − refunded) and amount, sorted by quantity;
    on the printout the top 10, with the full list on screen and saved.
  - cancelled orders: count and value. Pending at close: always 0 (closing is refused otherwise).
  - first and last order (business day + number) and chain numbers in the period.
  - cash section: opening (from Z<n−1>, or starting cash), + cash sales, − cash refunds, = expected, counted, difference (short/over), reason, to bank, opening for next.
  - **grand totals** since the till started: sales total and refunds total (previous Z's + this period's).
- Z list in Back office → Reports (owner and manager accounts): all Z reports newest first; open one → printable; reprint marked **COPY**
  and logged.

## Non-goals
- SAF-T export (step 8; the saved Z data will feed it).
- Card reader settlement / matching SumUp payouts; cash drawer hardware; per-denomination counting; cash-in/cash-out during the day.
- Multiple stores, Nepal, other currencies; OCES signing (still an accountant question).

## Anti-goals (would be failure even if it "works")
- A Z report that can be changed, deleted, or that reads differently when reprinted.
- A sale that is on no Z, or on two.
- Figures computed or sent by the app.
- A cashier closing the day, or changing tax/receipt settings.
- Tax rate or day-close changed in the middle of an open period.

## Constraints
- Same patterns as earlier steps: tables select-only for members, writes only via `security definer` functions with `search_path = ''`;
  staff identity via the staff session token; frozen rows via `private.frozen_guard`; audit_log entries; integer øre; VAT
  `round(total*rate/(100+rate))` per sale (so the report's VAT is the **sum of each sale's saved VAT**, not recomputed).
- Each database change is shown to the owner in plain words and applied only after their OK; tested locally first
  (`supabase/tests/60_zreport.sql`), unit tests, Playwright e2e against the mock.
- Brand colours: cobalt blue, snow white, acid lime accent.

## Design (for the builder)
### Data
- `settings`: add `address text`, `cvr text` (null or 8 digits), `phone text`; keep `receipt_header` as an optional extra line.
  Revoke direct insert/update from `authenticated`; drop the insert/update policies.
- `public.z_reports` (frozen; select for store owner/manager accounts and the till account — the till must print it):
  `id`, `store_id`, `z_no` (1, 2, 3… per store, unique), `from_seq`/`to_seq` (chain numbers covered; from = previous to + 1),
  `period_start`, `period_end` (timestamptz), `closed_by` (staff), `approved_by` (staff), `opening_ore`, `expected_ore`,
  `counted_ore`, `difference_ore`, `reason`, `to_bank_ore`, `next_opening_ore`, `grand_sales_ore`, `grand_refunds_ore`,
  `report jsonb` (all figures and lists as printed), `created_at`, `prev_hash`, `hash` (SHA-256 over the report and the hash of
  the last sale in the period and the previous Z hash).
  Triggers: no update, delete or truncate.
- Business-day numbering of orders is unchanged.

### Functions
- `private.period_report(store, from_seq, to_seq) returns jsonb` — the one place figures are computed (used by X and Z).
- `public.x_report(token)` — any staff session; returns the figures since the last Z + pending orders list + opening cash; logs `x_report`.
- `public.close_day(token, counted_ore, to_bank_ore, reason, manager, manager_pin, starting_ore)` — locks the store's Z sequence,
  refuses while pending sales exist, checks inputs and approval (wrong PIN answered not raised, like refunds), freezes the period
  at the current last chain number, inserts the Z, logs `z_report`. Returns `{ok:true, z_id, z_no}` or `{ok:false, reason}`.
  Concurrent sales: a sale finishing at the same moment either gets a chain number before the lock (on this Z) or after (next Z).
- `public.save_settings(store, …)` — owner account only (`is_store_owner`); tax rate / day close only when no finished or pending
  sale since the last Z; logs `settings_saved` with from → to.
- Reprint is a read of `z_reports` plus a logging call `public.z_reprinted(z_id)`.

### App
- Back office tabs: Staff | Menu | Card reader | **Settings** (owner only) | **Reports**.
- Till: "End of day" link → X preview → "Close day" form (counted, to bank, live difference, reason when ≠ 0, manager + PIN) → Z printout.
- Receipt (and reports) show address, CVR ("CVR 12345678") and phone under the shop name.
- Printouts reuse the receipt layout (80 mm).

## Left to the builder
- Exact SQL of the period calculation, chain hash input format, screen layout details, test data.
- Whether X previews get their own counter (not required).

## Open for the accountant (unchanged / new)
- OCES signing; cash drawer hardware; whether the Z must also be stored as PDF or kept a minimum number of years (the database keeps it forever).
