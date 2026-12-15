# Step 7 — Owner settings and end-of-day (Z) report — plan

Spec: `docs/superpowers/specs/2026-12-15-step7-settings-zreport-design.md`. Same patterns as steps 3–6.

## Review focus (inputs the spec implies, each pinned by a test)
1. A sale finishing while the day is being closed → it lands on exactly one Z (chain-number range, store row lock).
2. A refund of an order from an earlier Z → counted on the Z where the refund happened.
3. Card payment still waiting, or an unpaid order → Close day refused, orders listed.
4. Difference of 0 with no reason → allowed; difference ≠ 0 with blank reason → refused.
5. Manager/owner changing tax rate while sales are open → refused; manager (not owner) account → refused entirely.

## Task 1 — Database (migration `zreport`), tests `supabase/tests/60_zreport.sql`
- `settings`: + `address`, `cvr` (null or `^[0-9]{8}$`), `phone`; drop insert/update policies, revoke insert/update.
- `z_reports` as in the spec; select for `private.is_store_member`; frozen triggers; unique (store_id, z_no).
- `private.period_report(p_store uuid, p_from bigint, p_to bigint) returns jsonb` keys:
  `sales {count,total_ore,vat_ore}`, `refunds {count,total_ore,vat_ore}`, `net_ore`, `vat [{rate,sales_vat_ore,refund_vat_ore,net_vat_ore,net_ex_vat_ore}]`,
  `methods {cash_in_ore,cash_out_ore,card_in_ore,card_out_ore}`, `dine {eat_in_ore,takeaway_ore}` (net),
  `staff [{staff_id,name,sales_count,sales_ore,refunds_count,refunds_ore}]`,
  `items [{name,line_type,qty,amount_ore}]` (net qty: sale lines − refund lines, by name+line_type, sorted qty desc),
  `cancelled {count,total_ore}`, `first {business_day,order_no}`, `last {…}`, `seq {from,to}`.
- `public.x_report(p_token text) returns jsonb`: figures + `pending [{sale_id,order_no,business_day,total_ore,card_pending}]`
  + `opening_ore` (null before the first Z) + `last_z_no`; logs `x_report`.
- `public.close_day(p_token, p_counted_ore int, p_to_bank_ore int, p_reason text, p_manager uuid, p_manager_pin text, p_starting_ore int) returns jsonb`.
  Lock: `select … from stores where id = store for update`; `finish_sale` must take the same lock so ordering is total.
  Errors: pending → 'finish or cancel the open orders first'; first Z without starting cash → 'enter the starting cash';
  amounts 0..100 000 000 øre; to bank > counted → 'more to the bank than is in the drawer'; difference ≠ 0 and reason < 3 chars
  → 'write why the cash is short' / '… over'. Bad approval → `{ok:false, reason}` (PIN attempt kept).
  Hash: `sha256(prev_hash || z_no || from_seq || to_seq || last sale hash || report::text || cash fields)`.
- `public.save_settings(p_store, p_name, p_address, p_cvr, p_phone, p_header, p_footer, p_tax_rate numeric, p_day_close time) returns void`:
  owner only; tax/day close changed only when no sale with chain_seq > last Z to_seq and no pending sale; logs `settings_saved {changes}`.
- `public.z_reprinted(p_z uuid) returns void`: logs `z_reprint`.
- Tests: totals on a known mix (cash/card/eat-in/takeaway/meal/extra/refund/cancel), X equals Z figures, Z1 needs starting cash,
  Z2 opening = Z1 counted − bank, reasons, pending blocks, approval cases, refund of an old order lands on the next Z,
  no sale on two Z / none missing, frozen, chain, settings permissions and the open-sales rule, anon/other shop denied.
  Mutation-check at least: no pending check, no reason check, owner check removed from save_settings.

## Task 2 — App logic `src/zreport.ts` + `tests/zreport.test.ts`
- `cashDifference(expected, counted)` → `{ore, kind: 'even'|'short'|'over'}`; `nextOpening(counted, bank)`;
  `validateClose({counted, bank, reason, diff, first, starting})` → message | null (same texts as the database).
- `api.ts`: `xReport`, `closeDay`, `listZ`, `getZ`, `zReprinted`, `saveSettings`, `getSettings` (all settings fields). Unit tests like the others.

## Task 3 — Screens
- `screens/zreport.ts`: `reportHtml(report, settings, storeName, opts {kind:'X'|'Z', copy?})` printable (80 mm);
  `endOfDayScreen` (X preview, pending list, Close day form: counted, to bank, live difference, reason, manager + PIN, starting cash on first Z).
- `screens/settings.ts` (owner only tab), `screens/reports.ts` (Z list → open → print, COPY on reprints).
- Receipt shows address, CVR, phone. Sell screen link "End of day". Back office tabs Settings (owner) and Reports.
- e2e scenario `t-zreport` in the scratchpad mock: X preview, refused with open order, short without reason refused, close Z1, reprint COPY, settings save.

## Then
Run all tests, commit, push; explain the database change to the owner and apply only after their OK.
