-- Online orders, recording one: a paid pickup order from the (future) app, priced from the menu, in the till's books,
-- on the kitchen screen and the reports; refused when online orders are closed, the slot is full, or the money doesn't match.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-0000000099b1','owner99b@x'), ('00000000-0000-0000-0000-0000000099b2','till99b@x');
insert into public.stores (id, name) values ('99b00000-0000-0000-0000-000000000001','App Shop');
-- The business day changes 18 hours from now, so pickups later today are always inside it whenever the test runs.
insert into public.settings (store_id, tax_rate, timezone, currency, business_day_close) values
  ('99b00000-0000-0000-0000-000000000001', 25, 'Europe/Copenhagen', 'DKK',
   date_trunc('minute', (now() at time zone 'Europe/Copenhagen') - interval '6 hours')::time);
insert into public.store_members values
  ('99b00000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000099b1','owner', now()),
  ('99b00000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000099b2','till', now());

-- The menu: Classic 65 kr (Bacon +10 kr), Coke 25 kr, Classic Meal 90 kr (Classic + Coke), Shake 40 kr (sold out).
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099b1';
do $$
declare s uuid := '99b00000-0000-0000-0000-000000000001'; c uuid; g uuid; classic uuid; coke uuid; meal uuid;
begin
  insert into t.vars values ('ap_cash', public.upsert_staff(s, null, 'Cash99b', t.role(s, 'cashier'), '191919', true));
  insert into t.vars values ('ap_mgr', public.upsert_staff(s, null, 'Mgr99b', t.role(s, 'manager'), '292929', true));
  perform t.unlock(s, 'manager');
  c := public.save_category(s, null, 'Burgers', 1, true);
  g := public.save_modifier_group(s, null, 'Extras', null, '[{"name":"Bacon","price_ore":1000}]'::jsonb);
  classic := public.save_item(s, null, c, 'Classic', 'item', 6500, true, 1, array[g], null);
  coke := public.save_item(s, null, c, 'Coke', 'item', 2500, true, 2, null, null);
  meal := public.save_item(s, null, c, 'Classic Meal', 'meal', 9000, true, 3, null,
    jsonb_build_array(jsonb_build_object('name','Burger','options',jsonb_build_array(jsonb_build_object('item_id',classic,'price_ore',0))),
                      jsonb_build_object('name','Drink','options',jsonb_build_array(jsonb_build_object('item_id',coke,'price_ore',0)))));
  insert into t.vars values ('ap_shake', public.save_item(s, null, c, 'Shake', 'item', 4000, false, 4, null, null));
  insert into t.vars values ('ap_lines', jsonb_build_array(
    jsonb_build_object('item_id', classic, 'qty', 2, 'extras', jsonb_build_array((select id from public.modifiers where group_id = g))),
    jsonb_build_object('item_id', meal, 'qty', 1, 'choices', jsonb_build_array(
      jsonb_build_object('slot_id', (select id from public.meal_slots where meal_item_id = meal and name = 'Burger'), 'item_id', classic),
      jsonb_build_object('slot_id', (select id from public.meal_slots where meal_item_id = meal and name = 'Drink'), 'item_id', coke))))::text);
end $$;
reset role;

-- The till sells the same lines first (cash), so the online order can be compared with it.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099b2';
do $$
declare s uuid := '99b00000-0000-0000-0000-000000000001'; tok text; r jsonb;
begin
  tok := (select token from public.start_staff_session_by_code(s, '191919'));
  insert into t.vars values ('ap_tok', tok);
  r := public.create_sale(tok, 'takeaway', t.v('ap_lines')::jsonb);
  perform public.pay_cash(tok, (r->>'sale_id')::uuid, (r->>'total_ore')::int);
  insert into t.vars values ('ap_till_sale', r->>'sale_id'), ('ap_total', r->>'total_ore'), ('ap_till_no', r->>'order_no');
end $$;
reset role;

-- An order as the app would send it (as superuser: nobody else may call it).
create function t.online(p_pickup timestamptz, p_ref text, p_paid int default null, p_name text default 'Anna',
                         p_lines jsonb default null) returns jsonb language sql as $$
  select private.record_online_order('99b00000-0000-0000-0000-000000000001', jsonb_build_object(
    'customer_name', p_name, 'pickup_at', p_pickup, 'lines', coalesce(p_lines, t.v('ap_lines')::jsonb),
    'paid_ore', coalesce(p_paid, t.v('ap_total')::int), 'payment_ref', p_ref)) $$;
create function t.earliest() returns timestamptz language sql stable as $$
  select (private.online_status('99b00000-0000-0000-0000-000000000001')->>'earliest_pickup')::timestamptz $$;

do $$
declare s uuid := '99b00000-0000-0000-0000-000000000001'; j jsonb; sid uuid; p timestamptz := t.earliest() + interval '30 minutes';
  a text; b text;
begin
  j := t.online(p, 'pay_1');
  sid := (j->>'sale_id')::uuid;
  if not (j->>'ok')::boolean or (j->>'pickup_at')::timestamptz <> p or (j->>'order_no')::int <> t.v('ap_till_no')::int + 1 then
    raise exception 'record %', j;
  end if;
  insert into t.vars values ('ap_online', sid::text), ('ap_pickup', p::text), ('ap_day', private.business_day_at(s, now())::text);
  if not exists (select 1 from public.sales x where x.id = sid and x.channel = 'online' and x.dine = 'takeaway' and x.status = 'paid'
                 and x.staff_id is null and x.user_id is null and x.customer_name = 'Anna' and x.pickup_at = p
                 and x.total_ore = t.v('ap_total')::int and x.hash is not null) then
    raise exception 'online sale row %', (select to_jsonb(x) from public.sales x where x.id = sid);
  end if;
  -- Exactly the lines the till makes for the same order.
  select string_agg(l.line_no || l.line_type || l.name || l.qty || ':' || l.line_total_ore || ':' || coalesce(l.cost_ore, -1), ',' order by l.line_no)
    into a from public.sale_lines l where l.sale_id = sid;
  select string_agg(l.line_no || l.line_type || l.name || l.qty || ':' || l.line_total_ore || ':' || coalesce(l.cost_ore, -1), ',' order by l.line_no)
    into b from public.sale_lines l where l.sale_id = t.v('ap_till_sale')::uuid;
  if a is distinct from b then raise exception 'lines differ: % vs %', a, b; end if;
  if (select count(*) from public.payments x where x.sale_id = sid and x.method = 'online' and x.external_ref = 'pay_1'
      and x.amount_ore = t.v('ap_total')::int) <> 1 or (select count(*) from public.payments x where x.sale_id = sid) <> 1 then
    raise exception 'payment';
  end if;
  if not exists (select 1 from public.kitchen_tickets k where k.sale_id = sid and k.status = 'new') then raise exception 'kitchen ticket'; end if;
  if not exists (select 1 from public.audit_log a where a.store_id = s and a.action = 'online_order' and a.entity_id = sid::text
                 and (a.details->>'order_no')::int = (j->>'order_no')::int and (a.details->>'total_ore')::int = t.v('ap_total')::int) then
    raise exception 'audit';
  end if;

  -- Refusals.
  perform t.expect_error(format('select t.online(%L, %L)', p, 'pay_1'), 'that payment was already used');
  perform t.expect_error(format('select t.online(%L, %L, %s)', p, 'pay_x1', t.v('ap_total')::int - 1), 'the paid amount does not match the menu prices');
  perform t.expect_error(format('select t.online(%L, %L, %s)', p, 'pay_x2', t.v('ap_total')::int + 1), 'the paid amount does not match the menu prices');
  perform t.expect_error(format('select t.online(%L, %L, null, %L)', p, 'pay_x3', ''), 'give a name of 1 to 40 characters');
  perform t.expect_error(format('select t.online(%L, %L, null, %L)', p, 'pay_x4', repeat('a', 41)), 'give a name of 1 to 40 characters');
  perform t.expect_error(format('select t.online(%L, %L)', t.earliest() - interval '5 minutes', 'pay_x5'), 'that pickup time is too early');
  perform t.expect_error(format('select t.online(%L, %L)', now() + interval '2 days', 'pay_x6'), 'pickup must be today');
  perform t.expect_error(format('select t.online(null, %L)', 'pay_x7'), 'choose a pickup time');
  perform t.expect_error(format('select t.online(%L, %L)', p, ''), 'payment reference');
  perform t.expect_error(format('select t.online(%L, %L, 4000, %L, %L)', p, 'pay_x8', 'Bo',
    jsonb_build_array(jsonb_build_object('item_id', t.v('ap_shake'), 'qty', 1))), 'Shake is sold out');
  perform t.expect_error(format('select t.online(%L, %L, 10000, %L, %L)', p, 'pay_x9', 'Bo',
    jsonb_build_array(jsonb_build_object('giftcard', jsonb_build_object('value_ore', 10000)))), 'gift cards can''t be bought online yet');
  perform t.expect_error(format('select t.online(%L, %L, 0, %L, %L)', p, 'pay_x10', 'Bo', '[]'), 'the order is empty');
  -- Nothing of the refused orders was kept.
  if (select count(*) from public.sales x where x.store_id = s and x.channel = 'online') <> 1 then raise exception 'refused orders left rows'; end if;

  -- The slot is full: at most online_slot_max online orders per 15 minutes.
  update public.settings set online_slot_max = 2 where store_id = s;
  perform t.online(p, 'pay_2', null, 'Ben');
  perform t.expect_error(format('select t.online(%L, %L)', p, 'pay_3'), 'that pickup time is full');
  -- The next slot is free.
  perform t.online(p + interval '15 minutes', 'pay_3', null, 'Cai');
  update public.settings set online_slot_max = 3 where store_id = s;

  -- Paused, closed, delayed.
  update public.settings set online_mode = 'paused', online_paused_until = now() + interval '15 minutes' where store_id = s;
  perform t.expect_error(format('select t.online(%L, %L)', p + interval '1 hour', 'pay_4'), 'online orders are paused');
  update public.settings set online_mode = 'closed', online_paused_until = null, online_closed_day = private.business_day_at(s, now()) where store_id = s;
  perform t.expect_error(format('select t.online(%L, %L)', p + interval '1 hour', 'pay_4'), 'online orders are closed for today');
  update public.settings set online_mode = 'open', online_closed_day = null where store_id = s;
  a := t.earliest()::text;
  update public.settings set online_mode = 'delayed', online_delay_min = 30 where store_id = s;
  perform t.expect_error(format('select t.online(%L, %L)', a, 'pay_4'), 'that pickup time is too early');
  perform t.online(a::timestamptz + interval '30 minutes', 'pay_4', null, 'Dee');
  update public.settings set online_mode = 'open', online_delay_min = 0 where store_id = s;

  -- The receipt chain is whole with till and online orders mixed.
  if exists (select 1 from public.sales x where x.store_id = s and x.hash is not null
             and x.hash <> private.sale_hash(x.id, x.status, x.finished_at, x.chain_seq, x.prev_hash)) then
    raise exception 'bad hash';
  end if;
  if has_function_privilege('authenticated', 'private.record_online_order(uuid,jsonb)', 'execute')
     or has_function_privilege('anon', 'private.record_online_order(uuid,jsonb)', 'execute')
     or has_function_privilege('authenticated', 'private.price_food_line(uuid,jsonb,int)', 'execute') then
    raise exception 'grants';
  end if;
end $$;

-- The till reads it: kitchen, today's orders, the order itself, the X report; it can't refund it.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099b2';
do $$
declare s uuid := '99b00000-0000-0000-0000-000000000001'; tok text := t.v('ap_tok'); mgr text; sid uuid := t.v('ap_online')::uuid; j jsonb; k jsonb;
  online_total int := (select sum(x.total_ore) from t.sales x where x.store_id = s and x.channel = 'online');
begin
  mgr := (select token from public.start_staff_session_by_code(s, '292929'));
  select e into k from jsonb_array_elements(public.kitchen_orders(mgr, now() - interval '1 day')) e where e->>'sale_id' = sid::text;
  if k->>'channel' <> 'online' or k->>'customer_name' <> 'Anna' or (k->>'pickup_at')::timestamptz <> t.v('ap_pickup')::timestamptz then
    raise exception 'kitchen ticket %', k;
  end if;
  select e into k from jsonb_array_elements(public.kitchen_orders(mgr, now() - interval '1 day')) e where e->>'sale_id' = t.v('ap_till_sale');
  if k->>'channel' <> 'till' or k->>'customer_name' is not null then raise exception 'till ticket %', k; end if;
  select e into k from jsonb_array_elements(public.till_orders(tok, t.v('ap_day')::date)) e where e->>'id' = sid::text;
  if k->>'channel' <> 'online' or k->>'customer_name' <> 'Anna' or k->'methods' <> '["online"]'::jsonb then raise exception 'till_orders %', k; end if;
  j := public.order_detail(s, sid, tok);
  if j->'sale'->>'channel' <> 'online' or j->'sale'->>'customer_name' <> 'Anna' or j->'sale'->>'pickup_at' is null
     or j->'payments'->0->>'method' <> 'online' then
    raise exception 'order_detail %', j->'sale';
  end if;
  j := public.x_report(tok);
  if (j #>> '{report,methods,online_in_ore}')::int <> online_total or (j #>> '{report,methods,online_out_ore}')::int <> 0
     or (j #>> '{report,methods,cash_in_ore}')::int <> t.v('ap_total')::int then
    raise exception 'x_report methods %', j #> '{report,methods}';
  end if;
  -- Online orders show in the staff list under their own name, so the list adds up to the total.
  if not exists (select 1 from jsonb_array_elements(j #> '{report,staff}') e where e->>'name' = 'Online orders' and e->>'staff_id' is null) then
    raise exception 'staff list %', j #> '{report,staff}';
  end if;
  perform t.expect_error(format('select public.create_refund(%L, %L, %L, %L, %L, null, null)', tok, sid,
    jsonb_build_array(jsonb_build_object('line_no', 1, 'qty', 1)), 'cold food', 'cash'),
    'Online orders are refunded through the app''s payment company');
  -- Close the day: the Z has the online money on its own line; expected cash is the till's cash only.
  j := public.close_day(tok, t.v('ap_total')::int, 0, null, t.v('ap_mgr')::uuid, '292929', 0);
  if not (j->>'ok')::boolean then raise exception 'close_day %', j; end if;
  insert into t.vars values ('ap_z', j->>'z_id');
end $$;
reset role;
do $$
declare z public.z_reports := (select z from public.z_reports z where z.id = t.v('ap_z')::uuid);
begin
  if (z.report #>> '{methods,online_in_ore}')::int <> (select sum(x.total_ore) from public.sales x
        where x.store_id = '99b00000-0000-0000-0000-000000000001' and x.channel = 'online')
     or z.expected_ore <> t.v('ap_total')::int or z.difference_ore <> 0 then
    raise exception 'z %', z.report -> 'methods';
  end if;
end $$;

-- The owner's history: the Online filter finds exactly the online orders.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099b1';
do $$
declare s uuid := '99b00000-0000-0000-0000-000000000001'; d date := t.v('ap_day')::date; j jsonb;
begin
  perform t.unlock(s, 'manager');
  j := public.order_history(s, d - 1, d + 1, '{"channel":"online"}', 0);
  if (j #>> '{totals,orders}')::int <> 4 or exists (select 1 from jsonb_array_elements(j->'rows') e where e->>'channel' <> 'online')
     or not exists (select 1 from jsonb_array_elements(j->'rows') e where e->>'customer_name' = 'Anna' and e->>'staff_name' is null) then
    raise exception 'history online %', j;
  end if;
  j := public.order_history(s, d - 1, d + 1, '{"channel":"till"}', 0);
  if (j #>> '{totals,orders}')::int <> 1 then raise exception 'history till %', j -> 'totals'; end if;
  j := public.order_history(s, d - 1, d + 1, '{"method":"online"}', 0);
  if (j #>> '{totals,orders}')::int <> 4 then raise exception 'history method online %', j -> 'totals'; end if;
  perform t.expect_error(format('select public.order_history(%L, %L, %L, %L, 0)', s, d, d, '{"channel":"phone"}'), 'choose till or online');
  if (public.order_detail(s, t.v('ap_online')::uuid)->'sale'->>'channel') <> 'online' then raise exception 'back office detail'; end if;
end $$;
reset role;

-- The new columns are frozen like the rest of a sale, even while it is waiting to be paid.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099b2';
do $$
declare r jsonb := public.create_sale(t.v('ap_tok'), 'eat_in', jsonb_build_array(jsonb_build_object('item_id',
  (select id from public.menu_items where store_id = '99b00000-0000-0000-0000-000000000001' and name = 'Coke'), 'qty', 1)));
begin
  insert into t.vars values ('ap_pending', r->>'sale_id');
end $$;
reset role;
do $$
begin
  perform t.expect_error(format('update public.sales set customer_name = %L where id = %L', 'Eve', t.v('ap_pending')), 'nothing else about it may change');
  perform t.expect_error(format('update public.sales set channel = %L, status = %L where id = %L', 'online', 'paid', t.v('ap_pending')), 'nothing else about it may change');
  perform t.expect_error(format('update public.sales set pickup_at = now() where id = %L', t.v('ap_online')), 'a finished sale can never be changed');
end $$;
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099b2';
do $$ begin perform public.cancel_sale(t.v('ap_tok'), t.v('ap_pending')::uuid); end $$;
reset role;

-- Someone without "See today's orders" can't open an online order (it has no staff member to match them against).
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099b1';
do $$
declare s uuid := '99b00000-0000-0000-0000-000000000001'; r uuid;
begin
  perform t.unlock(s, 'manager');
  r := public.save_role(s, null, 'Sell only', array[]::text[]);
  perform public.upsert_staff(s, null, 'Seller99b', r, '393939', true);
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099b2';
do $$
declare s uuid := '99b00000-0000-0000-0000-000000000001'; tok text := (select token from public.start_staff_session_by_code(s, '393939'));
begin
  perform t.expect_error(format('select public.order_detail(%L, %L, %L)', s, t.v('ap_online'), tok), 'not allowed');
end $$;
reset role;
