-- Step 6 tests: refunds. Runs after 20_sales / 40_card and reuses their store, staff (Cass cashier 1234, Max manager 9999),
-- menu, Vault secrets and the scripted SumUp stand-in.
\set ON_ERROR_STOP 1
create function t.failed(p_staff uuid) returns int language sql security definer as
  $$ select failed_attempts from public.staff where id = p_staff $$;  -- test-only peek at a hidden column
grant execute on function t.failed(uuid) to authenticated;
-- The other shop (from 30_kitchen) gets a manager, to prove our refunds can't be approved by another shop's manager.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000b4'; select t.unlock_all();
do $$ begin
  insert into t.vars values ('oskar', public.upsert_staff('40000000-0000-0000-0000-000000000004', null, 'Oskar', t.role('40000000-0000-0000-0000-000000000004', 'manager'), '444401', true));
  perform t.unlock_all();
end $$;
reset role;
-- Fixtures: a second manager to test the lockout without locking Max, and a paired reader again (40_card removed it).
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e1'; select t.unlock_all();
do $$ begin
  insert into t.vars values ('mia', public.upsert_staff('30000000-0000-0000-0000-000000000003', null, 'Mia', t.role('30000000-0000-0000-0000-000000000003', 'manager'), '555500', true));
  perform t.unlock_all();
end $$;
reset role;
insert into public.card_readers (store_id, sumup_reader_id, name) values ('30000000-0000-0000-0000-000000000003', 'rdr_REFUNDTEST', 'Counter');

set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f1'; select t.unlock_all();  -- till account, Cass signed in
do $$
declare
  tok text := (select v from t.vars where k='token');
  burger text := (select v from t.vars where k='burger'); fries text := (select v from t.vars where k='fries');
  coke text := (select v from t.vars where k='coke'); meal text := (select v from t.vars where k='meal');
  cheese text := (select v from t.vars where k='cheese'); bacon text := (select v from t.vars where k='bacon');
  s_burger text := (select v from t.vars where k='slot_burger'); s_side text := (select v from t.vars where k='slot_side');
  s_drink text := (select v from t.vars where k='slot_drink');
  max_id uuid := (select v from t.vars where k='manager'); cass uuid := (select v from t.vars where k='cashier');
  mia uuid := (select v from t.vars where k='mia');
  r jsonb; sale uuid; rf jsonb; rs record; n int; i int; lines jsonb;
begin
  -- A cash sale: 2 × burger with cheese (2 × 70) + fries 30 = 170 kr.
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(
    jsonb_build_object('item_id', burger, 'qty', 2, 'extras', jsonb_build_array(cheese)),
    jsonb_build_object('item_id', fries)));
  sale := (r->>'sale_id')::uuid;
  perform public.pay_cash(tok, sale, 20000);
  insert into t.vars values ('cash_sale', sale);
  lines := '[{"line_no":1,"qty":1}]';

  -- Approval
  rf := public.create_refund(tok, sale, lines, 'Wrong order', 'cash', max_id, '000000');
  if (rf->>'ok')::boolean or rf->>'reason' <> 'invalid' then raise exception 'wrong PIN should be refused: %', rf; end if;
  if t.failed(max_id) <> 1 then raise exception 'a wrong PIN must count'; end if;
  rf := public.create_refund(tok, sale, lines, 'Wrong order', 'cash', cass, '123400');
  if rf->>'reason' <> 'not_manager' then raise exception 'a cashier cannot approve: %', rf; end if;
  rf := public.create_refund(tok, sale, lines, 'Wrong order', 'cash', (select v from t.vars where k='oskar')::uuid, '444401');
  if rf->>'reason' <> 'not_manager' then raise exception 'another shop''s staff cannot approve: %', rf; end if;
  for i in 1..5 loop rf := public.create_refund(tok, sale, lines, 'Wrong order', 'cash', mia, '111100'); end loop;
  rf := public.create_refund(tok, sale, lines, 'Wrong order', 'cash', mia, '555500');
  if rf->>'reason' <> 'locked' then raise exception 'five wrong PINs lock the manager: %', rf; end if;
  if exists (select 1 from public.sales where refers_to = sale) then raise exception 'nothing may be refunded without approval'; end if;

  -- Input checks
  perform t.expect_error(format('select public.create_refund(%L, %L, %L, %L, %L, %L, %L)', tok, sale, lines, 'x', 'cash', max_id, '999900'), 'short reason');
  perform t.expect_error(format('select public.create_refund(%L, %L, %L, %L, %L, %L, %L)', tok, sale, lines, 'Wrong order', 'bank', max_id, '999900'), 'cash or card');
  perform t.expect_error(format('select public.create_refund(%L, %L, %L, %L, %L, %L, %L)', tok, sale, '[]', 'Wrong order', 'cash', max_id, '999900'), 'choose what to refund');
  perform t.expect_error(format('select public.create_refund(%L, %L, %L, %L, %L, %L, %L)', tok, sale, '[{"line_no":2,"qty":1}]', 'Wrong order', 'cash', max_id, '999900'), 'not part of this order');
  perform t.expect_error(format('select public.create_refund(%L, %L, %L, %L, %L, %L, %L)', tok, sale, '[{"line_no":1,"qty":3}]', 'Wrong order', 'cash', max_id, '999900'), 'only 2');
  perform t.expect_error(format('select public.create_refund(%L, %L, %L, %L, %L, %L, %L)', tok, sale, '[{"line_no":1,"qty":1},{"line_no":1,"qty":1}]', 'Wrong order', 'cash', max_id, '999900'), 'chosen twice');
  perform t.expect_error(format('select public.create_refund(%L, %L, %L, %L, %L, %L, %L)', tok, sale, lines, 'Wrong order', 'card', max_id, '999900'), 'choose cash');

  -- 1 burger with its cheese, cash, approved by Max: 70 kr back, moms 14.
  rf := public.create_refund(tok, sale, lines, 'Wrong order', 'cash', max_id, '999900');
  if not (rf->>'ok')::boolean or (rf->>'total_ore')::int <> 7000 then raise exception 'refund: %', rf; end if;
  select * into rs from public.sales where id = (rf->>'refund_id')::uuid;
  if rs.kind <> 'refund' or rs.refers_to <> sale or rs.status <> 'paid' or rs.vat_ore <> 1400 or rs.dine <> 'eat_in' or rs.chain_seq is null then
    raise exception 'refund sale not right: %', row_to_json(rs); end if;
  if (select count(*) from public.sale_lines where sale_id = rs.id) <> 2
     or not exists (select 1 from public.sale_lines where sale_id = rs.id and line_no = 2 and parent_line_no = 1 and name = 'Cheese' and qty = 1 and line_total_ore = 500)
  then raise exception 'refund lines should be 1 burger + its cheese'; end if;
  if not exists (select 1 from public.payments where sale_id = rs.id and method = 'cash' and amount_ore = 7000) then raise exception 'cash out expected'; end if;
  if (select approved_by from public.refunds where sale_id = rs.id) <> max_id then raise exception 'approver must be kept'; end if;
  if t.failed(max_id) <> 0 then raise exception 'a correct PIN resets the count'; end if;

  -- What is left: 1 burger, 1 fries.
  perform t.expect_error(format('select public.create_refund(%L, %L, %L, %L, %L, %L, %L)', tok, sale, '[{"line_no":1,"qty":2}]', 'Wrong order', 'cash', max_id, '999900'), 'only 1');
  rf := public.create_refund(tok, sale, '[{"line_no":1,"qty":1},{"line_no":3,"qty":1}]', 'Customer complaint', 'cash', max_id, '999900');
  if (rf->>'total_ore')::int <> 10000 then raise exception 'second refund should be 70 + 30: %', rf; end if;
  perform t.expect_error(format('select public.create_refund(%L, %L, %L, %L, %L, %L, %L)', tok, sale, '[{"line_no":3,"qty":1}]', 'Again', 'cash', max_id, '999900'), 'only 0');
  -- A refund itself can't be refunded; nor an unpaid or cancelled order.
  perform t.expect_error(format('select public.create_refund(%L, %L, %L, %L, %L, %L, %L)', tok, rf->>'refund_id', lines, 'Oops', 'cash', max_id, '999900'), 'only a paid sale');
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', burger)));
  perform t.expect_error(format('select public.create_refund(%L, %L, %L, %L, %L, %L, %L)', tok, r->>'sale_id', lines, 'Oops', 'cash', max_id, '999900'), 'only a paid sale');
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);

  -- A meal: the whole meal with its choices and their extras comes back, parents kept.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', meal, 'choices', jsonb_build_array(
    jsonb_build_object('slot_id', s_burger, 'item_id', burger, 'extras', jsonb_build_array(bacon)),
    jsonb_build_object('slot_id', s_side, 'item_id', fries),
    jsonb_build_object('slot_id', s_drink, 'item_id', coke)))));
  perform public.pay_cash(tok, (r->>'sale_id')::uuid, (r->>'total_ore')::int);
  rf := public.create_refund(tok, (r->>'sale_id')::uuid, '[{"line_no":1,"qty":1}]', 'Cold food', 'cash', max_id, '999900');
  if (rf->>'total_ore')::int <> (r->>'total_ore')::int then raise exception 'whole meal back: % vs %', rf, r; end if;
  if (select string_agg(line_no || ':' || coalesce(parent_line_no::text, '-') || ':' || name, ',' order by line_no)
      from public.sale_lines where sale_id = (rf->>'refund_id')::uuid)
     <> (select string_agg(line_no || ':' || coalesce(parent_line_no::text, '-') || ':' || name, ',' order by line_no)
      from public.sale_lines where sale_id = (r->>'sale_id')::uuid)
  then raise exception 'meal lines should be copied with the same shape'; end if;

  -- Card: pay by card, refund part of it back to the card through SumUp.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', burger, 'qty', 2)));
  sale := (r->>'sale_id')::uuid;
  perform t.sumup_says('POST', '%/readers/rdr_REFUNDTEST/checkout', 201, '{"data":{"client_transaction_id":"ctid-r1"}}');
  rf := public.card_start(tok, sale);
  perform t.sumup_says('GET', '%ctid-r1', 200, '{"id":"7f0b2e9c-1111-2222-3333-444455556666","transaction_code":"TXR1","status":"SUCCESSFUL","amount":130,"currency":"DKK"}');
  if public.card_check(tok, (rf->>'attempt_id')::uuid)->>'status' <> 'successful' then raise exception 'card sale should be paid'; end if;
  insert into t.vars values ('card_sale', sale);

  -- SumUp refuses → nothing recorded.
  n := (select count(*) from public.sales where refers_to = sale);
  perform t.sumup_says('POST', '%/v0.1/me/refund/7f0b2e9c-1111-2222-3333-444455556666', 409, '{"detail":"The transaction is not refundable in its current state"}');
  perform t.expect_error(format('select public.create_refund(%L, %L, %L, %L, %L, %L, %L)', tok, sale, lines, 'Wrong order', 'card', max_id, '999900'), 'not refundable');
  if (select count(*) from public.sales where refers_to = sale) <> n then raise exception 'a failed card refund must leave nothing behind'; end if;

  -- SumUp accepts → refund of 1 burger (65 kr) back to the card.
  perform t.sumup_says('POST', '%/v0.1/me/refund/7f0b2e9c-1111-2222-3333-444455556666', 204, '');
  rf := public.create_refund(tok, sale, lines, 'Wrong order', 'card', max_id, '999900');
  if not (rf->>'ok')::boolean or (rf->>'total_ore')::int <> 6500 then raise exception 'card refund: %', rf; end if;
  if (select content::jsonb from t.last_call()) <> '{"amount": 65.00}'::jsonb then raise exception 'SumUp should be asked for 65.00'; end if;
  if not exists (select 1 from public.payments where sale_id = (rf->>'refund_id')::uuid and method = 'card' and amount_ore = 6500 and external_ref = 'TXR1') then
    raise exception 'card refund payment should carry the SumUp reference'; end if;
  -- The other burger may go back in cash instead.
  rf := public.create_refund(tok, sale, lines, 'Customer complaint', 'cash', max_id, '999900');
  if not (rf->>'ok')::boolean then raise exception 'cash refund of a card order: %', rf; end if;

  -- Direct writes are refused.
  perform t.expect_error(format('insert into public.refunds (sale_id, original_sale_id, store_id, reason, approved_by, lines) values (%L, %L, %L, %L, %L, %L)',
    sale, sale, '30000000-0000-0000-0000-000000000003', 'x', max_id, '[]'), 'permission denied');
  if (select count(*) from public.refunds) < 5 then raise exception 'the till should see the refunds'; end if;
end $$;
reset role;

-- Another shop can't refund our orders, even with its own valid PIN sign-in and its own manager.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000b4'; select t.unlock_all();
do $$ declare ss record; olga uuid := (select id from public.staff where display_name = 'Olga'); begin
  select * into ss from public.start_staff_session_by_code((select store_id from public.staff where id = olga), '444400');
  perform t.expect_error(format('select public.create_refund(%L, %L, %L, %L, %L, %L, %L)', ss.token, (select v from t.vars where k='cash_sale'),
    '[{"line_no":1,"qty":1}]', 'Wrong order', 'cash', olga, '444400'), 'order not found');
  if (select count(*) from public.refunds) <> 0 then raise exception 'other shop must not see refunds'; end if;
end $$;
reset role;
set role anon;
do $$ begin
  perform t.expect_error('select public.create_refund(''x'', gen_random_uuid(), ''[]'', ''x'', ''cash'', gen_random_uuid(), ''1'')', 'permission denied');
end $$;
reset role;

-- Permanence, chain and log (database owner).
do $$ declare bad int; begin
  perform t.expect_error('update public.refunds set reason = ''changed''', 'can never be changed');
  perform t.expect_error('delete from public.refunds', 'can never be changed');
  select count(*) into bad from public.sales s where s.hash is not null
    and s.hash <> private.sale_hash(s.id, s.status, s.finished_at, s.chain_seq, s.prev_hash);
  if bad <> 0 then raise exception 'hash chain broken'; end if;
  if (select count(*) from public.audit_log where action = 'refund') <> 5 then raise exception 'each refund is logged'; end if;
  if exists (select 1 from public.sales s where s.kind = 'refund' and not exists (select 1 from public.refunds r where r.sale_id = s.id)) then
    raise exception 'every refund has its details'; end if;
end $$;
