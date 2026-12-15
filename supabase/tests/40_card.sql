-- Step 5 tests: SumUp card payments, with SumUp's answers scripted through the local http stand-in.
-- Runs after 20_sales.sql / 30_kitchen.sql and reuses their store, staff ticket and menu.
\set ON_ERROR_STOP 1
-- Test helpers run as the database owner, so the app role never needs access to the locked private_net schema.
create function t.sumup_says(p_method text, p_uri_like text, p_status int, p_content text) returns void
language sql security definer as $$
  -- A new answer replaces any left over (a failed step undoes the "used" mark of the answer it consumed).
  update private_net.fake_http_script set used = true where not used;
  insert into private_net.fake_http_script (method, uri_like, status, content) values (p_method, p_uri_like, p_status, p_content);
$$;
create function t.calls() returns int language sql security definer as $$ select count(*)::int from private_net.fake_http_log $$;
create function t.last_call() returns setof private_net.fake_http_log language sql security definer as
  $$ select * from private_net.fake_http_log order by id desc limit 1 $$;
grant execute on function t.sumup_says(text, text, int, text), t.calls(), t.last_call() to authenticated;

-- ===== Before the Vault is filled in =====
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e1'; select t.unlock_all();  -- owner
do $$
declare s uuid := '30000000-0000-0000-0000-000000000003'; st jsonb;
begin
  st := public.card_status(s);
  if (st->>'key_set')::boolean or (st->>'merchant_set')::boolean or st->>'reader_id' is not null then
    raise exception 'nothing should be set up yet: %', st; end if;
  perform t.expect_error(format('select public.card_pair_reader(%L, %L, %L)', s, 'ABCD1234', 'Counter'), 'not set up yet');
end $$;
-- A till without a paired reader is told so (before anything is sent anywhere).
set test.uid = '00000000-0000-0000-0000-0000000000f1'; select t.unlock_all();
do $$
declare tok text := (select v from t.vars where k='token'); r jsonb;
begin
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', (select v from t.vars where k='burger'))));
  perform t.expect_error(format('select public.card_start(%L, %L)', tok, r->>'sale_id'), 'no card reader is paired');
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);
end $$;
reset role;

-- The owner types the secrets into the Vault (dashboard).
insert into vault.secrets (name, secret) values ('sumup_api_key', 'sup_sk_test_FAKE'), ('sumup_merchant_code', 'MTEST123');

-- ===== Pairing the reader =====
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f1'; select t.unlock_all();  -- till account: not a manager
do $$ begin
  perform t.expect_error(format('select public.card_pair_reader(%L, %L, %L)', '30000000-0000-0000-0000-000000000003', 'ABCD1234', 'Counter'), 'not allowed');
end $$;
set test.uid = '00000000-0000-0000-0000-0000000000e1'; select t.unlock_all();  -- owner
do $$
declare s uuid := '30000000-0000-0000-0000-000000000003'; id uuid; st jsonb; l record;
begin
  perform t.expect_error(format('select public.card_pair_reader(%L, %L, %L)', s, 'ab/../x', 'Counter'), 'pairing code');
  perform t.expect_error(format('select public.card_pair_reader(%L, %L, %L)', s, 'ABCD1234', ''), 'give the reader a name');
  perform t.sumup_says('POST', '%/v0.1/merchants/MTEST123/readers', 400, '{"errors":{"detail":"Pairing code expired"}}');
  perform t.expect_error(format('select public.card_pair_reader(%L, %L, %L)', s, 'ABCD1234', 'Counter'), 'Pairing code expired');
  perform t.sumup_says('POST', '%/v0.1/merchants/MTEST123/readers', 201, '{"id":"rdr_3MSAFM23CK82VSTT","name":"Counter"}');
  id := public.card_pair_reader(s, 'abcd1234', 'Counter');
  select * into l from t.last_call();
  if l.uri <> 'https://api.sumup.com/v0.1/merchants/MTEST123/readers' or l.auth <> 'Bearer sup_sk_test_FAKE'
     or l.content::jsonb <> '{"pairing_code":"ABCD1234","name":"Counter"}'::jsonb then
    raise exception 'pairing request was not right: % % %', l.uri, l.auth, l.content; end if;
  st := public.card_status(s);
  if not (st->>'key_set')::boolean or st->>'reader_name' <> 'Counter' or (st->>'reader_id')::uuid <> id then raise exception 'status: %', st; end if;
  if st::text like '%sup_sk%' or st::text like '%MTEST%' then raise exception 'secrets must never come back to the app'; end if;
  insert into t.vars values ('reader', id);
end $$;
reset role;

-- ===== Taking card payments (till account, cashier ticket) =====
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f1'; select t.unlock_all();
do $$
declare
  tok text := (select v from t.vars where k='token');
  burger text := (select v from t.vars where k='burger');
  r jsonb; c jsonb; sale uuid; att uuid; n int; l record;
begin
  -- 1. Approved: one burger, 65 kr.
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', burger)));
  sale := (r->>'sale_id')::uuid;
  perform t.sumup_says('POST', '%/readers/rdr_3MSAFM23CK82VSTT/checkout', 201, '{"data":{"client_transaction_id":"ctid-0001"}}');
  c := public.card_start(tok, sale);
  if c->>'status' <> 'pending' then raise exception 'start: %', c; end if;
  att := (c->>'attempt_id')::uuid;
  select * into l from t.last_call();
  if l.content::jsonb -> 'total_amount' <> '{"currency":"DKK","minor_unit":2,"value":6500}'::jsonb then
    raise exception 'the server total must be sent in øre: %', l.content; end if;
  -- Pressing Card again while waiting gives the same attempt and sends nothing new.
  n := t.calls();
  if (public.card_start(tok, sale)->>'attempt_id')::uuid <> att or t.calls() <> n then raise exception 'second start must reuse the attempt'; end if;
  perform t.expect_error(format('select public.cancel_sale(%L, %L)', tok, sale), 'still waiting on the reader');
  perform t.expect_error(format('select public.pay_cash(%L, %L, 10000)', tok, sale), 'still waiting on the reader');

  perform t.sumup_says('GET', '%/v2.1/merchants/MTEST123/transactions?client_transaction_id=ctid-0001', 404, '{"message":"Not found"}');
  if public.card_check(tok, att)->>'status' <> 'pending' then raise exception 'no card yet = pending'; end if;
  perform t.sumup_says('GET', '%client_transaction_id=ctid-0001', 200, '{"status":"PENDING","amount":65.0,"currency":"DKK"}');
  if public.card_check(tok, att)->>'status' <> 'pending' then raise exception 'PENDING = pending'; end if;
  perform t.sumup_says('GET', '%client_transaction_id=ctid-0001', 200,
    '{"id":"x","transaction_code":"TEENSK4W2K","status":"SUCCESSFUL","amount":65.0,"currency":"DKK"}');
  c := public.card_check(tok, att);
  if c->>'status' <> 'successful' or c->>'transaction_code' <> 'TEENSK4W2K' then raise exception 'check: %', c; end if;
  if (select status from public.sales where id = sale) <> 'paid' then raise exception 'sale should be paid'; end if;
  if not exists (select 1 from public.payments where sale_id = sale and method = 'card' and amount_ore = 6500 and external_ref = 'TEENSK4W2K') then
    raise exception 'card payment with SumUp reference expected'; end if;
  if not exists (select 1 from public.kitchen_tickets where sale_id = sale) then raise exception 'kitchen ticket expected'; end if;
  n := t.calls();
  if public.card_check(tok, att)->>'status' <> 'successful' or t.calls() <> n then raise exception 'finished attempts are not asked again'; end if;
  perform t.expect_error(format('select public.card_start(%L, %L)', tok, sale), 'already paid');

  -- 2. SumUp charged a different amount: never marked paid, flagged.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', burger)));
  sale := (r->>'sale_id')::uuid;
  perform t.sumup_says('POST', '%/checkout', 201, '{"data":{"client_transaction_id":"ctid-0002"}}');
  att := (public.card_start(tok, sale)->>'attempt_id')::uuid;
  perform t.sumup_says('GET', '%ctid-0002', 200, '{"transaction_code":"TXWRONG","status":"SUCCESSFUL","amount":6.5,"currency":"DKK"}');
  c := public.card_check(tok, att);
  if c->>'status' <> 'failed' or not (c->>'mismatch')::boolean then raise exception 'mismatch: %', c; end if;
  if (select status from public.sales where id = sale) <> 'pending' then raise exception 'wrong amount must not pay the order'; end if;
  insert into t.vars values ('mismatch_sale', sale);

  -- 3. Then declined on a new try, then paid in cash.
  perform t.sumup_says('POST', '%/checkout', 201, '{"data":{"client_transaction_id":"ctid-0003"}}');
  att := (public.card_start(tok, sale)->>'attempt_id')::uuid;
  perform t.sumup_says('GET', '%ctid-0003', 200, '{"transaction_code":"TXDECL","status":"FAILED","amount":65.0,"currency":"DKK"}');
  if public.card_check(tok, att)->>'status' <> 'failed' then raise exception 'declined = failed'; end if;
  perform public.pay_cash(tok, sale, 10000);
  if (select status from public.sales where id = sale) <> 'paid' then raise exception 'cash after a declined card should work'; end if;

  -- 4. Reader offline: nothing waits, the till is told.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', burger)));
  sale := (r->>'sale_id')::uuid;
  perform t.sumup_says('POST', '%/checkout', 422, '{"errors":{"detail":"Reader is offline"}}');
  c := public.card_start(tok, sale);
  if c->>'status' <> 'failed' or c->>'message' not like '%switched on and online%' then raise exception 'offline: %', c; end if;
  if (select failure_reason from public.card_attempts where id = (c->>'attempt_id')::uuid) not like '%Reader is offline%' then
    raise exception 'the reason should be kept'; end if;

  -- 5. Cancel on the till before any card: becomes cancelled once SumUp has nothing for 20 s; then the order can be cancelled.
  perform t.sumup_says('POST', '%/checkout', 201, '{"data":{"client_transaction_id":"ctid-0005"}}');
  att := (public.card_start(tok, sale)->>'attempt_id')::uuid;
  perform t.sumup_says('POST', '%/readers/rdr_3MSAFM23CK82VSTT/terminate', 204, '');
  perform public.card_cancel(tok, att);
  perform t.sumup_says('GET', '%ctid-0005', 404, '');
  if public.card_check(tok, att)->>'status' <> 'pending' then raise exception 'just after cancel, still wait for SumUp'; end if;
  insert into t.vars values ('cancel_att', att), ('cancel_sale', sale);
end $$;
reset role;
-- (time passes)
alter table public.card_attempts disable trigger card_attempts_guard;
update public.card_attempts set cancel_requested_at = now() - interval '30 seconds' where id = (select v from t.vars where k='cancel_att')::uuid;
alter table public.card_attempts enable trigger card_attempts_guard;

set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f1'; select t.unlock_all();
do $$
declare tok text := (select v from t.vars where k='token'); burger text := (select v from t.vars where k='burger');
        att uuid := (select v from t.vars where k='cancel_att'); sale uuid := (select v from t.vars where k='cancel_sale');
        r jsonb; c jsonb;
begin
  perform t.sumup_says('GET', '%ctid-0005', 404, '');
  if public.card_check(tok, att)->>'status' <> 'cancelled' then raise exception 'should be cancelled now'; end if;
  perform public.cancel_sale(tok, sale);

  -- 6. Cancel pressed, but the customer had already paid: it counts as paid.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', burger)));
  perform t.sumup_says('POST', '%/checkout', 201, '{"data":{"client_transaction_id":"ctid-0006"}}');
  att := (public.card_start(tok, (r->>'sale_id')::uuid)->>'attempt_id')::uuid;
  perform t.sumup_says('POST', '%/terminate', 409, '{"message":"too late"}');
  perform public.card_cancel(tok, att);
  perform t.sumup_says('GET', '%ctid-0006', 200, '{"transaction_code":"TXLATE","status":"SUCCESSFUL","amount":65,"currency":"DKK"}');
  if public.card_check(tok, att)->>'status' <> 'successful' then raise exception 'paid after all should be paid'; end if;

  -- 7. Internet down / wrong key: plain messages, nothing changes.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', burger)));
  perform t.sumup_says('POST', '%/checkout', 0, '');
  perform t.expect_error(format('select public.card_start(%L, %L)', tok, r->>'sale_id'), 'cannot reach SumUp');
  perform t.sumup_says('POST', '%/checkout', 401, '{"message":"invalid token"}');
  perform t.expect_error(format('select public.card_start(%L, %L)', tok, r->>'sale_id'), 'SumUp refused the key');
  if exists (select 1 from public.card_attempts where sale_id = (r->>'sale_id')::uuid) then raise exception 'no attempt should be left behind'; end if;
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);

  -- 8. Direct access is refused.
  perform t.expect_error('select * from vault.decrypted_secrets', 'permission denied');
  perform t.expect_error('select private.vault_secret(''sumup_api_key'')', 'permission denied');
  perform t.expect_error('select * from private.sumup(''GET'', ''/v0.1/me'')', 'permission denied');
  perform t.expect_error('select private_net.http_set_curlopt(''CURLOPT_URL'', ''https://example.com'')', 'permission denied');
  perform t.expect_error('select * from private_net.fake_http_log', 'permission denied');
  perform t.expect_error(format('update public.card_attempts set status = %L where id = %L', 'successful', att), 'permission denied');
  perform t.expect_error(format('insert into public.card_readers (store_id, sumup_reader_id, name) values (%L, %L, %L)',
    '30000000-0000-0000-0000-000000000003', 'rdr_x', 'x'), 'permission denied');
  if (select count(*) from public.card_attempts) < 6 then raise exception 'the till should see its store''s attempts'; end if;
end $$;
reset role;

-- ===== Other shop and anonymous =====
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000b4'; select t.unlock_all();
do $$ declare ss record; begin
  if (select count(*) from public.card_attempts) + (select count(*) from public.card_readers) <> 0 then raise exception 'other shop must see nothing'; end if;
  perform t.expect_error(format('select public.card_status(%L)', '30000000-0000-0000-0000-000000000003'), 'not allowed');
  select * into ss from public.start_staff_session_by_code((select store_id from public.staff where id = (select id from public.staff where display_name = 'Olga')), '444400');
  perform t.expect_error(format('select public.card_check(%L, %L)', ss.token, (select v from t.vars where k='cancel_att')), 'card payment not found');
  perform t.expect_error(format('select public.card_cancel(%L, %L)', ss.token, (select v from t.vars where k='cancel_att')), 'card payment not found');
  perform t.expect_error(format('select public.card_start(%L, %L)', ss.token, (select v from t.vars where k='mismatch_sale')), 'order not found');
  perform t.expect_error(format('select public.card_remove_reader(%L, %L)', '30000000-0000-0000-0000-000000000003', (select v from t.vars where k='reader')), 'not allowed');
end $$;
reset role;
set role anon;
do $$ begin
  perform t.expect_error('select public.card_start(''x'', gen_random_uuid())', 'permission denied');
  perform t.expect_error('select public.card_status(gen_random_uuid())', 'permission denied');
end $$;
reset role;

-- ===== Permanence, chain and log (as the database owner) =====
do $$ declare bad int; begin
  perform t.expect_error('delete from public.card_attempts', 'can never be deleted');
  perform t.expect_error('update public.card_attempts set status = ''pending'' where status = ''successful''', 'can never be changed');
  perform t.expect_error('truncate public.card_attempts', 'can never be changed');
  select count(*) into bad from public.sales s where s.hash is not null
    and s.hash <> private.sale_hash(s.id, s.status, s.finished_at, s.chain_seq, s.prev_hash);
  if bad <> 0 then raise exception 'hash chain broken'; end if;
  if not exists (select 1 from public.audit_log where action = 'card_amount_mismatch') then raise exception 'mismatch must be logged'; end if;
  if (select count(*) from public.audit_log where action = 'sale_paid' and details->>'method' = 'card') <> 2 then raise exception 'card sales logged'; end if;
end $$;
-- Removing the reader
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e1'; select t.unlock_all();
do $$ begin
  perform public.card_remove_reader('30000000-0000-0000-0000-000000000003', (select v from t.vars where k='reader')::uuid);
  if public.card_status('30000000-0000-0000-0000-000000000003')->>'reader_id' is not null then raise exception 'reader should be gone'; end if;
end $$;
reset role;
