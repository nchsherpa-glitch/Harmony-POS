-- Kitchen extras: ingredients on menu items, and how many of each item were sold today.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-00000000009a','owner90@x'), ('00000000-0000-0000-0000-00000000009b','till90@x'),
  ('00000000-0000-0000-0000-00000000009c','owner91@x');
insert into public.stores (id, name) values ('90000000-0000-0000-0000-000000000009','Kitchen Shop'), ('90000000-0000-0000-0000-000000000010','Other Kitchen Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('90000000-0000-0000-0000-000000000009', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('90000000-0000-0000-0000-000000000009','00000000-0000-0000-0000-00000000009a','owner', now()),
  ('90000000-0000-0000-0000-000000000009','00000000-0000-0000-0000-00000000009b','till', now()),
  ('90000000-0000-0000-0000-000000000010','00000000-0000-0000-0000-00000000009c','owner', now());

-- Owner: staff and menu: 2 burgers, a coke and a meal deal (burger + coke).
set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000009a';
do $$
declare s uuid := '90000000-0000-0000-0000-000000000009'; b uuid; d uuid; g uuid; classic uuid; dbl uuid; coke uuid; meal uuid;
begin
  insert into t.vars values ('k9_cash', public.upsert_staff(s, null, 'Cash9', t.role(s, 'cashier'), '191919', true));
  insert into t.vars values ('k9_mgr', public.upsert_staff(s, null, 'Mgr9', t.role(s, 'manager'), '292929', true));
  perform t.unlock(s, 'manager');
  b := public.save_category(s, null, 'Burgers', 1, true);
  d := public.save_category(s, null, 'Drinks', 2, true);
  g := public.save_modifier_group(s, null, 'Extras', null, '[{"name":"Bacon","price_ore":1000}]'::jsonb);
  classic := public.save_item(s, null, b, 'Classic', 'item', 6500, true, 1, array[g], null);
  dbl := public.save_item(s, null, b, 'Double', 'item', 8500, true, 2, null, null);
  coke := public.save_item(s, null, d, 'Coke', 'item', 2500, true, 1, null, null);
  meal := public.save_item(s, null, b, 'Classic Meal', 'meal', 9000, true, 3, null,
    jsonb_build_array(jsonb_build_object('name','Burger','options',jsonb_build_array(jsonb_build_object('item_id',classic,'price_ore',0),
                                                                                       jsonb_build_object('item_id',dbl,'price_ore',1500))),
                      jsonb_build_object('name','Drink','options',jsonb_build_array(jsonb_build_object('item_id',coke,'price_ore',0)))));
  insert into t.vars values ('k9_classic', classic), ('k9_dbl', dbl), ('k9_coke', coke), ('k9_meal', meal), ('k9_bacon', (select id::text from public.modifiers where group_id = g));

  -- Ingredients: typed by a manager, trimmed, at most 300 letters; empty clears them.
  perform public.set_item_ingredients(s, classic, '  Smashed beef patty, cheddar, pickles, onion, Buff sauce  ');
  if (select ingredients from public.menu_items where id = classic) <> 'Smashed beef patty, cheddar, pickles, onion, Buff sauce' then
    raise exception 'ingredients not saved: %', (select ingredients from public.menu_items where id = classic); end if;
  perform public.set_item_ingredients(s, dbl, 'Two patties');
  perform public.set_item_ingredients(s, dbl, '');
  if (select ingredients from public.menu_items where id = dbl) <> '' then raise exception 'ingredients not cleared'; end if;
  perform t.expect_error(format('select public.set_item_ingredients(%L, %L, %L)', s, classic, repeat('x', 301)), 'at most 300');
  perform t.expect_error(format('select public.set_item_ingredients(%L, %L, %L)', s, gen_random_uuid(), 'x'), 'menu item not found');
  perform t.expect_error(format('update public.menu_items set ingredients = %L', 'x'), 'permission denied');
  if not exists (select 1 from public.audit_log where action = 'item_ingredients' and entity_id = classic::text) then raise exception 'not logged'; end if;
end $$;
reset role;

-- Another shop's owner can't change them.
set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000009c'; select t.unlock_all();
select t.expect_error(format('select public.set_item_ingredients(%L, %L, %L)', '90000000-0000-0000-0000-000000000009',
  (select v from t.vars where k = 'k9_classic'), 'x'), 'not allowed');
reset role;

-- Till: sell, then ask the kitchen counts.
set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000009b';
do $$
declare s uuid := '90000000-0000-0000-0000-000000000009'; cash text; mgr text; r jsonb; sid uuid; j jsonb;
  slot_b uuid := (select id from public.meal_slots where meal_item_id = t.v('k9_meal')::uuid and name = 'Burger');
  slot_d uuid := (select id from public.meal_slots where meal_item_id = t.v('k9_meal')::uuid and name = 'Drink');
  qty int;
begin
  cash := (select token from public.start_staff_session_by_code(s, '191919'));
  mgr := (select token from public.start_staff_session_by_code(s, '292929'));
  -- The setting-up of the menu could not be done from the till.
  perform t.expect_error(format('select public.set_item_ingredients(%L, %L, %L)', s, t.v('k9_classic'), 'x'), 'not allowed');

  -- Paid: 2 Classic with bacon + 1 Coke, and a meal with a Double and a Coke.
  r := public.create_sale(cash, 'eat_in', jsonb_build_array(
    jsonb_build_object('item_id', t.v('k9_classic'), 'qty', 2, 'extras', jsonb_build_array(t.v('k9_bacon'))),
    jsonb_build_object('item_id', t.v('k9_coke'), 'qty', 1)));
  sid := (r->>'sale_id')::uuid;
  perform public.pay_cash(cash, sid, (r->>'total_ore')::int);
  r := public.create_sale(cash, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('k9_meal'), 'qty', 1,
    'choices', jsonb_build_array(jsonb_build_object('slot_id', slot_b, 'item_id', t.v('k9_dbl')), jsonb_build_object('slot_id', slot_d, 'item_id', t.v('k9_coke'))))));
  perform public.pay_cash(cash, (r->>'sale_id')::uuid, (r->>'total_ore')::int);
  -- Not counted: an order still waiting for payment, and a cancelled one.
  r := public.create_sale(cash, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', t.v('k9_classic'), 'qty', 5)));
  r := public.create_sale(cash, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', t.v('k9_dbl'), 'qty', 5)));
  perform public.cancel_sale(cash, (r->>'sale_id')::uuid);
  -- Refund 1 Classic: taken off today's count.
  perform public.create_refund(cash, sid, '[{"line_no":1,"qty":1}]', 'Dropped it', 'cash', t.v('k9_mgr')::uuid, '292929');

  -- Only managers use the kitchen screen.
  perform t.expect_error(format('select public.kitchen_today(%L)', cash), 'only a manager can use the kitchen screen');
  perform t.expect_error(format('select public.kitchen_today(%L)', 'made-up'), 'PIN sign-in has expired');
  j := public.kitchen_today(mgr);
  if j->>'business_day' <> (select business_day::text from public.sales where store_id = s order by created_at desc limit 1) then raise exception 'wrong day %', j; end if;
  -- Classic 2 - 1 = 1, Double 1 (from the meal), Coke 2. Meals themselves and extras are not counted.
  if (select jsonb_object_agg(x->>'item_id', (x->>'qty')::int) from jsonb_array_elements(j->'items') x) <>
     jsonb_build_object(t.v('k9_classic'), 1, t.v('k9_dbl'), 1, t.v('k9_coke'), 2) then raise exception 'counts wrong: %', j; end if;
end $$;
reset role;

-- Anonymous visitors can call none of it.
set role anon;
select t.expect_error(format('select public.kitchen_today(%L)', 'x'), 'permission denied');
select t.expect_error(format('select public.set_item_ingredients(%L, %L, %L)', '90000000-0000-0000-0000-000000000009', gen_random_uuid(), 'x'), 'permission denied');
reset role;
