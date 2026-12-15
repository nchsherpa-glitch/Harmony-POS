# Step 6 — Refunds (and corrections)

A paid sale is never changed. A correction = refund (new entry) + new sale.

## Database (migration `refunds`)
- `card_attempts.sumup_transaction_id` (SumUp's payment id, needed for card refunds); `card_check` now stores it.
- `refunds` (refund sale → original sale, reason, approving manager, `[{line_no, qty}]` of the original's top-level lines);
  frozen, readable by store members only.
- `create_refund(token, sale, lines, reason, method, manager, manager_pin)`:
  - Only paid sales of kind `sale`, of this store; one refund of an order at a time (row lock).
  - Quantities checked against what is still refundable; each chosen line is copied with everything under it
    (extras, meal parts) at the ORIGINAL prices; moms from the original rate.
  - Approver: active manager/owner of THIS store, PIN via `verify_pin`. A wrong PIN returns `{ok:false}` instead of raising,
    so the failed attempt is kept and 5 wrong PINs lock that manager.
  - New sale `kind='refund'`, `refers_to` the original, own order number, payment (cash out / card back), finished and
    hash-chained, logged (`refund`).
  - Card: only if the original was paid by card through the till; SumUp `POST /v0.1/me/refund/{id}` is the LAST step, so a
    SumUp refusal leaves nothing recorded. Never more than is left on the card payment.
- Tests `supabase/tests/50_refunds.sql`; mutation-checked (no "already refunded" check, wrong PIN raising, approver from any shop).

## App
- Sell screen → **Orders & refunds**: orders of a business day (Copenhagen, 04:00 day change), search by number,
  day totals. Open an order: receipt, print, "Already refunded", **Refund…**.
- Refund form: quantities per item (or everything left), reason (quick choices or typed), cash / back to card,
  manager + PIN. Result: refund receipt "REFUND · KREDITNOTA … for order #X", printable.
- `src/refund.ts` (what's refundable, expected total, business day) with unit tests.

## Not yet
- Card refunds can only be tried once SumUp is set up (end of the project).
