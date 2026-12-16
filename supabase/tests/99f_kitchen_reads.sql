-- The kitchen screen and the "unfinished card payment" warning read order details through checked functions
-- (the order tables themselves are locked since roles).
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-000000000f91','ownerf91@x'), ('00000000-0000-0000-0000-000000000f92','tillf92@x'),
  ('00000000-0000-0000-0000-000000000f93','otherf93@x');
insert into public.stores (id, name) values ('9f000000-0000-0000-0000-000000000001','Kitchen Read Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('9f000000-0000-0000-0000-000000000001', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('9f000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000f91','owner', now()),
  ('9f000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000f92','till', now());

set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000f91';
do $$
declare s uuid := '9f000000-0000-0000-0000-000000000001'; c uuid; g uuid; b uuid;
begin
  insert into t.vars values ('kr_own', public.upsert_staff(s, null, 'Own F', t.role(s, 'owner'), '606000', true));
  perform t.unlock(s, 'owner');
  insert into t.vars values ('kr_cash', public.upsert_staff(s, null, 'Cash F', t.role(s, 'cashier'), '626200', true));
  insert into t.vars values ('kr_mgr', public.upsert_staff(s, null, 'Mgr F', t.role(s, 'manager'), '636300', true));
  c := public.save_category(s, null, 'Burgers', 1, true);
  g := public.save_modifier_group(s, null, 'Extras', null, '[{"name":"Bacon","price_ore":1000}]'::jsonb);
  b := public.save_item(s, null, c, 'Buff', 'item', 8500, true, 1, array[g], null);
  insert into t.vars values ('kr_burger', b), ('kr_bacon', (select id::text from public.modifiers where group_id = g));
end $$;
reset role;

-- A paid burger with bacon, and an order left waiting on the card reader.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000f92';
do $$
declare s uuid := '9f000000-0000-0000-0000-000000000001'; tok text; r jsonb; k jsonb;
begin
  tok := (select token from public.start_staff_session_by_code(s, '626200'));
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', t.v('kr_burger'), 'extras', jsonb_build_array(t.v('kr_bacon')))));
  perform public.pay_cash(tok, (r->>'sale_id')::uuid, 9500);
  insert into t.vars values ('kr_sale', r->>'sale_id');
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('kr_burger'))));
  insert into t.vars values ('kr_card_sale', r->>'sale_id'), ('kr_ctok', tok);

  -- The cashier has no Kitchen tick: refused.
  perform t.expect_error(format('select public.kitchen_orders(%L, %L)', tok, now() - interval '1 hour'), 'only a manager can use the kitchen screen');

  -- The manager (Kitchen tick) sees the paid order with its lines, oldest first.
  tok := (select token from public.start_staff_session_by_code(s, '636300'));
  k := public.kitchen_orders(tok, now() - interval '1 hour');
  if jsonb_array_length(k) <> 1 then raise exception 'one paid order expected: %', k; end if;
  if k->0->>'sale_id' <> t.v('kr_sale') or k->0->>'status' <> 'new' or k->0->>'dine' <> 'eat_in'
     or (k->0->>'order_no')::int < 1 or k->0->>'paid_at' is null or k->0->>'updated_at' is null then raise exception 'ticket: %', k; end if;
  if jsonb_array_length(k->0->'lines') <> 2 or k->0->'lines'->1->>'name' <> 'Bacon' or (k->0->'lines'->1->>'parent_line_no')::int <> 1
     or k->0->'lines'->0->>'item_id' <> t.v('kr_burger') then raise exception 'lines: %', k->0->'lines'; end if;
  -- Collected orders and older ones are left out.
  perform public.set_ticket_status(tok, t.v('kr_sale')::uuid, 'collected');
  if jsonb_array_length(public.kitchen_orders(tok, now() - interval '1 hour')) <> 0 then raise exception 'collected should go'; end if;
  perform public.set_ticket_status(tok, t.v('kr_sale')::uuid, 'done');
  if jsonb_array_length(public.kitchen_orders(tok, now() + interval '1 minute')) <> 0 then raise exception 'older orders should go'; end if;
end $$;
reset role;

-- A card payment the till never heard back about.
insert into public.card_readers (id, store_id, sumup_reader_id, name) values ('9f000000-0000-0000-0000-0000000000c1', '9f000000-0000-0000-0000-000000000001', 'rdr_f', 'Front');
insert into public.card_attempts (store_id, sale_id, staff_id, reader_id, amount_ore, currency)
values ('9f000000-0000-0000-0000-000000000001', t.v('kr_card_sale')::uuid, t.v('kr_cash')::uuid, '9f000000-0000-0000-0000-0000000000c1', 8500, 'DKK');

set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000f92';
do $$
declare s uuid := '9f000000-0000-0000-0000-000000000001'; a jsonb;
begin
  a := public.open_card_attempts(s);
  if jsonb_array_length(a) <> 1 or a->0->>'sale_id' <> t.v('kr_card_sale') or (a->0->>'amount_ore')::int <> 8500
     or (a->0->>'order_no')::int < 1 or a->0->>'id' is null or a->0->>'created_at' is null then raise exception 'open card attempts: %', a; end if;
end $$;
reset role;

-- Another shop's account sees nothing of ours.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000f93';
select t.expect_error($q$select public.open_card_attempts('9f000000-0000-0000-0000-000000000001')$q$, 'not allowed');
select t.expect_error(format('select public.kitchen_orders(%L, now())', t.v('kr_ctok')), 'expired');
reset role;
