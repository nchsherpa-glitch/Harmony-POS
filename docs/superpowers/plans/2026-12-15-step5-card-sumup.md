# Step 5 — SumUp card payments (Solo, Cloud API)

## Decision
The SumUp key and merchant code live in the **Supabase Vault** (`sumup_api_key`, `sumup_merchant_code`), typed in by
the owner in the dashboard (Integrations → Vault → Secrets). The database talks to SumUp through the `http` extension,
installed in a schema (`private_net`) the app's roles cannot use. (On Supabase the extension is owned by
`supabase_admin`, so the extra per-function revoke in the migration has no effect there; the schema lock is what holds.
Verified live: as `authenticated` and `anon`, calling `private_net.http_get` → "permission denied for schema private_net".)
No Edge Function, no service_role key, nothing in the app, Git or chat. SumUp's webhook is unsigned, so it is not used:
the till asks `card_check` every 2 s, and only SumUp's own transaction record (status SUCCESSFUL, exact amount and
currency) makes an order paid.

## Database (migration `card_payments`)
- `card_readers` (one active per store), `card_attempts` (one waiting per sale; finished attempts frozen; never deleted).
- `private.vault_secret`, `private.sumup` (6 s timeout; plain messages for no internet / wrong key), `private.sumup_reason`.
- `card_status(store)` → what is set up (never the secrets). `card_pair_reader(store, code, name)` / `card_remove_reader` (managers).
- `card_start(token, sale)` → sends the server total (øre, DKK) to the reader; reuses an attempt already waiting;
  records "reader did not start" as a failed attempt.
- `card_check(token, attempt)` → asks SumUp: SUCCESSFUL + exact amount → payment (method card, `external_ref` =
  SumUp transaction code), sale finished and chained, kitchen ticket, log. Wrong amount → never paid, `card_amount_mismatch`
  logged. FAILED/CANCELLED → attempt ends. No transaction after a cancel (20 s) or after 5 min → cancelled / failed.
- `card_cancel(token, attempt)` → tells the reader to stop; the attempt stays waiting until SumUp says how it ended
  (the customer may already have paid).
- `cancel_sale` and `pay_cash` refuse while a card attempt for the order is waiting (no double payment).
- Tests: `supabase/tests/40_card.sql`, with a local stand-in for the http extension (`supabase/tests/fake_http`) that plays
  back scripted SumUp answers. Mutation-checked: accepting any amount, unlocking web requests, cash during a card wait.

## App
- Sell screen: **Card** button (off, with a hint, until SumUp is ready and a reader is paired). Card window: waiting →
  paid (receipt with "SumUp ref.") / declined or cancelled (Try card again · Pay cash instead · Cancel order payment) /
  wrong amount warning. A card payment left unfinished (till closed) shows a banner "Check it now".
- Back office → **Card reader**: checklist (key, merchant code, reader) and pairing with the code from the Solo.

## Testing order
1. SumUp sandbox merchant account + sandbox API key; Virtual Solo (virtual-solo.sumup.com). 2. Real Solo, still sandbox.
3. Live key (real money) only after the accountant has confirmed the legal-till setup.
