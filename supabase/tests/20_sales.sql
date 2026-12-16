-- Step 3 tests: staff tickets, server-side pricing, cash, order numbers, permanence, hash chain, access.
\set ON_ERROR_STOP 1
create schema if not exists t;
create table if not exists t.vars (k text primary key, v text);
grant usage on schema t to authenticated, anon;
grant select, insert, update on t.vars to authenticated;

-- Fixtures: a fresh store with owner, till account and an outsider.
insert into auth.users values
  ('00000000-0000-0000-0000-0000000000e1','owner3@x'), ('00000000-0000-0000-0000-0000000000f1','till3@x'),
  ('00000000-0000-0000-0000-0000000000a9','outsider3@x');
insert into public.stores (id, name) values ('30000000-0000-0000-0000-000000000003','Sales DK');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('30000000-0000-0000-0000-000000000003', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('30000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-0000000000e1','owner', now()),
  ('30000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-0000000000f1','till', now());

-- Owner builds staff and menu.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e1'; select t.unlock_all();
do $$
declare s uuid := '30000000-0000-0000-0000-000000000003'; cb uuid; cs uuid; cm uuid; g uuid; g2 uuid;
        burger uuid; fries uuid; large uuid; coke uuid; shake uuid; meal uuid; cheese uuid;
begin
  insert into t.vars values ('cashier', public.upsert_staff(s, null, 'Cass', t.role(s, 'cashier'), '123400', true));
  perform t.unlock_all();
  insert into t.vars values ('manager', public.upsert_staff(s, null, 'Max', t.role(s, 'manager'), '999900', true));
  perform t.unlock_all();
  cb := public.save_category(s, null, 'Burgers', 1, true);
  cs := public.save_category(s, null, 'Sides', 2, true);
  cm := public.save_category(s, null, 'Meals', 3, true);
  g := public.save_modifier_group(s, null, 'Burger extras', null,
        '[{"name":"Cheese","price_ore":500},{"name":"Bacon","price_ore":1000},{"name":"No onion","price_ore":0},{"name":"Old","price_ore":100,"active":false}]');
  g2 := public.save_modifier_group(s, null, 'Sauce (pick 1)', 1, '[{"name":"Ketchup","price_ore":0},{"name":"Mayo","price_ore":0}]');
  burger := public.save_item(s, null, cb, 'Classic Burger', 'item', 6500, true, 1, array[g], null);
  fries := public.save_item(s, null, cs, 'Fries', 'item', 3000, true, 1, array[g2], null);
  large := public.save_item(s, null, cs, 'Large fries', 'item', 3500, true, 2, null, null);
  coke := public.save_item(s, null, cs, 'Coke', 'item', 2500, true, 3, null, null);
  shake := public.save_item(s, null, cs, 'Shake', 'item', 4000, false, 4, null, null);  -- sold out
  meal := public.save_item(s, null, cm, 'Burger Meal', 'meal', 9900, true, 1, null, jsonb_build_array(
    jsonb_build_object('name','Burger','options', jsonb_build_array(jsonb_build_object('item_id', burger))),
    jsonb_build_object('name','Side','options', jsonb_build_array(jsonb_build_object('item_id', fries),
                                                                   jsonb_build_object('item_id', large, 'price_ore', 500))),
    jsonb_build_object('name','Drink','options', jsonb_build_array(jsonb_build_object('item_id', coke),
                                                                    jsonb_build_object('item_id', shake, 'price_ore', 1500)))));
  insert into t.vars values ('burger', burger), ('fries', fries), ('large', large), ('coke', coke), ('shake', shake), ('meal', meal);
  insert into t.vars select 'cheese', id from public.modifiers where group_id = g and name = 'Cheese';
  insert into t.vars select 'bacon', id from public.modifiers where group_id = g and name = 'Bacon';
  insert into t.vars select 'old', id from public.modifiers where group_id = g and name = 'Old';
  insert into t.vars select 'ketchup', id from public.modifiers where group_id = g2 and name = 'Ketchup';
  insert into t.vars select 'mayo', id from public.modifiers where group_id = g2 and name = 'Mayo';
  insert into t.vars select 'slot_' || lower(name), id from public.meal_slots where meal_item_id = meal;
end $$;
reset role;

-- ===== Till account at the counter =====
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f1'; select t.unlock_all();
do $$
declare
  ss record; tok text; r jsonb; r2 jsonb; c jsonb; sale uuid; n int;
  burger text := (select v from t.vars where k='burger'); fries text := (select v from t.vars where k='fries');
  large text := (select v from t.vars where k='large'); coke text := (select v from t.vars where k='coke');
  shake text := (select v from t.vars where k='shake'); meal text := (select v from t.vars where k='meal');
  cheese text := (select v from t.vars where k='cheese'); bacon text := (select v from t.vars where k='bacon');
  old text := (select v from t.vars where k='old'); ketchup text := (select v from t.vars where k='ketchup');
  mayo text := (select v from t.vars where k='mayo');
  s_burger text := (select v from t.vars where k='slot_burger'); s_side text := (select v from t.vars where k='slot_side');
  s_drink text := (select v from t.vars where k='slot_drink');
begin
  -- Staff tickets
  select * into ss from public.start_staff_session_by_code((select store_id from public.staff where id = (select v from t.vars where k='cashier')::uuid), '000000');
  if ss.ok or ss.token is not null then raise exception 'wrong PIN must not give a ticket'; end if;
  select * into ss from public.start_staff_session_by_code((select store_id from public.staff where id = (select v from t.vars where k='cashier')::uuid), '123400');
  if not ss.ok or length(ss.token) <> 64 or ss.member_role <> 'cashier' then raise exception 'correct PIN should give a ticket'; end if;
  tok := ss.token;
  insert into t.vars values ('token', tok);
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', 'made-up-ticket', 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', burger))), 'PIN sign-in has expired');

  -- Item with extras, qty 2, and a made-up price that must be ignored: 2 × (65 + 5) = 140 kr, moms 28 kr.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object(
         'item_id', burger, 'qty', 2, 'price_ore', 1, 'unit_price_ore', 1, 'extras', jsonb_build_array(cheese))));
  if (r->>'total_ore')::int <> 14000 then raise exception 'expected 14000 øre, got %', r->>'total_ore'; end if;
  if (r->>'vat_ore')::int <> 2800 then raise exception 'expected moms 2800, got %', r->>'vat_ore'; end if;
  if (r->>'order_no')::int <> 1 then raise exception 'first order of the day should be #1'; end if;
  sale := (r->>'sale_id')::uuid;
  if (select count(*) from t.sale_lines where sale_id = sale) <> 2 then raise exception 'burger + cheese = 2 lines'; end if;
  if (select status from t.sales where id = sale) <> 'pending' then raise exception 'new order should wait for payment'; end if;

  -- Cash
  perform t.expect_error(format('select public.pay_cash(%L, %L, 13999)', tok, sale), 'less than the total');
  c := public.pay_cash(tok, sale, 20000);
  if (c->>'change_ore')::int <> 6000 then raise exception 'change should be 60 kr'; end if;
  if (select status from t.sales where id = sale) <> 'paid' then raise exception 'sale should be paid'; end if;
  if (select status from public.kitchen_tickets where sale_id = sale) <> 'new' then raise exception 'kitchen should get the order'; end if;
  perform t.expect_error(format('select public.pay_cash(%L, %L, 20000)', tok, sale), 'already paid');
  perform t.expect_error(format('select public.cancel_sale(%L, %L)', tok, sale), 'need a refund');
  insert into t.vars values ('sale1', sale);

  -- Meal: Burger Meal 99 + Large fries 5 + Coke 0, burger with Bacon 10 → 114 kr
  r2 := public.create_sale(tok, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', meal, 'qty', 1, 'choices', jsonb_build_array(
          jsonb_build_object('slot_id', s_burger, 'item_id', burger, 'extras', jsonb_build_array(bacon)),
          jsonb_build_object('slot_id', s_side, 'item_id', large),
          jsonb_build_object('slot_id', s_drink, 'item_id', coke)))));
  if (r2->>'total_ore')::int <> 11400 then raise exception 'meal should be 11400 øre, got %', r2->>'total_ore'; end if;
  if (r2->>'order_no')::int <> 2 then raise exception 'second order should be #2'; end if;
  select count(*) into n from t.sale_lines where sale_id = (r2->>'sale_id')::uuid;
  if n <> 5 then raise exception 'meal + 3 choices + bacon = 5 lines, got %', n; end if;
  if (select parent_line_no from t.sale_lines where sale_id = (r2->>'sale_id')::uuid and line_type = 'extra') <>
     (select line_no from t.sale_lines where sale_id = (r2->>'sale_id')::uuid and slot_name = 'Burger') then
    raise exception 'bacon must belong to the burger inside the meal';
  end if;
  perform public.cancel_sale(tok, (r2->>'sale_id')::uuid);
  if (select status from t.sales where id = (r2->>'sale_id')::uuid) <> 'cancelled' then raise exception 'should be cancelled'; end if;
  if exists (select 1 from public.kitchen_tickets where sale_id = (r2->>'sale_id')::uuid) then raise exception 'unpaid orders never reach the kitchen'; end if;

  -- Order rules
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway', '[]'), 'order is empty');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'delivery',
    jsonb_build_array(jsonb_build_object('item_id', burger))), 'eat in or takeaway');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', shake))), 'Shake is sold out');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', burger, 'qty', 0))), 'between 1 and 99');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', burger, 'extras', jsonb_build_array(old)))), 'not available');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', coke, 'extras', jsonb_build_array(cheese)))), 'not available');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', burger, 'extras', jsonb_build_array(cheese, cheese)))), 'added twice');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', fries, 'extras', jsonb_build_array(ketchup, mayo)))), 'too many extras');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', meal, 'choices', jsonb_build_array(
      jsonb_build_object('slot_id', s_burger, 'item_id', burger), jsonb_build_object('slot_id', s_side, 'item_id', fries))))),
    'one choice for every step');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', meal, 'choices', jsonb_build_array(
      jsonb_build_object('slot_id', s_burger, 'item_id', burger), jsonb_build_object('slot_id', s_burger, 'item_id', burger),
      jsonb_build_object('slot_id', s_drink, 'item_id', coke))))), 'choose the side');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', meal, 'choices', jsonb_build_array(
      jsonb_build_object('slot_id', s_burger, 'item_id', coke), jsonb_build_object('slot_id', s_side, 'item_id', fries),
      jsonb_build_object('slot_id', s_drink, 'item_id', coke))))), 'not part of');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', meal, 'choices', jsonb_build_array(
      jsonb_build_object('slot_id', s_burger, 'item_id', burger), jsonb_build_object('slot_id', s_side, 'item_id', fries),
      jsonb_build_object('slot_id', s_drink, 'item_id', shake))))), 'Shake is sold out');

  -- The counter can never write sales directly or touch the log.
  perform t.expect_error(format('insert into public.sales (store_id, business_day, order_no, staff_id, user_id, dine, total_ore, vat_rate, vat_ore) values (%L, current_date, 99, %L, auth.uid(), %L, 0, 0, 0)',
    '30000000-0000-0000-0000-000000000003', (select v from t.vars where k='cashier'), 'takeaway'), 'permission denied');
  perform t.expect_error(format('update public.sales set total_ore = 1 where id = %L', sale), 'permission denied');
  perform t.expect_error(format('select public.log_action(%L, null, %L)', '30000000-0000-0000-0000-000000000003', 'fake'), 'permission denied');
  perform t.expect_error('select count(*) from public.staff_sessions', 'permission denied');
  perform t.expect_error('select count(*) from public.order_counters', 'permission denied');

  -- Order rows are read only through public.order_detail (roles); direct reads are refused.
  perform t.expect_error('select count(*) from public.sales', 'permission denied');
  perform public.end_staff_session(tok);
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', burger))), 'PIN sign-in has expired');
end $$;
reset role;

-- A ticket only works from the account that created it.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f1'; select t.unlock_all();
do $$ declare ss record; begin
  select * into ss from public.start_staff_session_by_code((select store_id from public.staff where id = (select v from t.vars where k='cashier')::uuid), '123400');
  update t.vars set v = ss.token where k = 'token';
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e1'; select t.unlock_all();
do $$ begin
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', (select v from t.vars where k='token'), 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', (select v from t.vars where k='burger')))), 'PIN sign-in has expired');
end $$;
reset role;

-- Outsider sees nothing.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000a9'; select t.unlock_all();
do $$ begin
  perform t.expect_error('select count(*) from public.sales', 'permission denied');
  perform t.expect_error('select count(*) from public.sale_lines', 'permission denied');
  perform t.expect_error('select count(*) from public.payments', 'permission denied');
  if (select count(*) from public.kitchen_tickets) <> 0 then raise exception 'outsider must not see sales'; end if;
end $$;
reset role;

-- ===== Permanence: even the database superuser is stopped =====
do $$
declare sale uuid := (select v from t.vars where k='sale1');
begin
  perform t.expect_error(format('update public.sales set total_ore = 1 where id = %L', sale), 'can never be changed');
  perform t.expect_error(format('update public.sales set status = %L where id = %L', 'cancelled', sale), 'can never be changed');
  perform t.expect_error(format('delete from public.sales where id = %L', sale), 'can never be deleted');
  perform t.expect_error(format('update public.sale_lines set unit_price_ore = 1 where sale_id = %L', sale), 'can never be changed');
  perform t.expect_error(format('delete from public.payments where sale_id = %L', sale), 'can never be changed');
  perform t.expect_error(format('insert into public.sale_lines (sale_id, store_id, line_no, line_type, name, qty, unit_price_ore, line_total_ore) values (%L, %L, 99, %L, %L, 1, 0, 0)',
    sale, '30000000-0000-0000-0000-000000000003', 'item', 'sneaky'), 'not finished');
  perform t.expect_error('truncate public.sale_lines', 'can never be changed');
end $$;

-- ===== Hash chain: each finished sale points at the previous one, and the stored hash matches the data =====
do $$
declare r record; prev text := null; seq bigint := 0;
begin
  for r in select * from t.sales where store_id = '30000000-0000-0000-0000-000000000003' and chain_seq is not null order by chain_seq loop
    seq := seq + 1;
    if r.chain_seq <> seq then raise exception 'chain numbers must have no gaps'; end if;
    if r.prev_hash is distinct from prev then raise exception 'sale % does not point at the previous sale', r.order_no; end if;
    if r.hash <> private.sale_hash(r.id, r.status, r.finished_at, r.chain_seq, r.prev_hash) then
      raise exception 'stored hash does not match sale %', r.order_no;
    end if;
    prev := r.hash;
  end loop;
  if seq <> 2 then raise exception 'expected 2 finished sales in the chain, found %', seq; end if;
end $$;

-- ===== Business day: before 04:00 Copenhagen time still counts as the previous day =====
do $$ begin
  if private.business_day_at('30000000-0000-0000-0000-000000000003', '2026-12-15 03:30:00+01') <> date '2026-12-14' then
    raise exception '03:30 should belong to the previous business day'; end if;
  if private.business_day_at('30000000-0000-0000-0000-000000000003', '2026-12-15 04:30:00+01') <> date '2026-12-15' then
    raise exception '04:30 should belong to the same day'; end if;
  if private.business_day_at('30000000-0000-0000-0000-000000000003', '2026-07-01 03:30:00+02') <> date '2026-06-30' then
    raise exception 'summer time must be handled'; end if;
end $$;

-- Logged
do $$ begin
  if (select count(*) from public.audit_log where store_id = '30000000-0000-0000-0000-000000000003'
      and action in ('sale_created','sale_paid','sale_cancelled')) <> 4 then raise exception 'sales should be logged'; end if;
end $$;
