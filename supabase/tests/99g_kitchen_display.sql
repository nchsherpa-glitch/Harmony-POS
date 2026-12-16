-- Kitchen display: the prep target (who may change it, logged) and the ingredients used today (refunds and leave-outs taken off).
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-0000000097a1','owner97a@x'), ('00000000-0000-0000-0000-0000000097a2','till97a@x'),
  ('00000000-0000-0000-0000-0000000097b1','owner97b@x'), ('00000000-0000-0000-0000-0000000097b2','till97b@x');
insert into public.stores (id, name) values ('97a00000-0000-0000-0000-000000000001','Display Shop'), ('97b00000-0000-0000-0000-000000000001','Display Shop B');
insert into public.settings (store_id, tax_rate, timezone, currency) values
  ('97a00000-0000-0000-0000-000000000001', 25, 'Europe/Copenhagen', 'DKK'), ('97b00000-0000-0000-0000-000000000001', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('97a00000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000097a1','owner', now()),
  ('97a00000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000097a2','till', now()),
  ('97b00000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000097b1','owner', now()),
  ('97b00000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000097b2','till', now());

-- Shop A: Classic (1 Patty, 20 g Cheddar, 15 g Onion), Bacon extra (30 g Bacon), a Shake (200 ml Milk), a meal with a Classic and a Coke.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000097a1';
do $$
declare s uuid := '97a00000-0000-0000-0000-000000000001'; c uuid; g uuid; classic uuid; coke uuid; shake uuid; meal uuid;
  patty uuid; ched uuid; onion uuid; bacon uuid; milk uuid;
begin
  insert into t.vars values ('kd_cash', public.upsert_staff(s, null, 'Cash97', t.role(s, 'cashier'), '171717', true));
  insert into t.vars values ('kd_mgr', public.upsert_staff(s, null, 'Mgr97', t.role(s, 'manager'), '272727', true));
  perform t.unlock(s, 'manager');
  c := public.save_category(s, null, 'Burgers', 1, true);
  g := public.save_modifier_group(s, null, 'Extras', null, '[{"name":"Bacon","price_ore":1000}]'::jsonb);
  classic := public.save_item(s, null, c, 'Classic', 'item', 6500, true, 1, array[g], null);
  coke := public.save_item(s, null, c, 'Coke', 'item', 2500, true, 2, null, null);
  shake := public.save_item(s, null, c, 'Shake', 'item', 4000, true, 3, null, null);
  meal := public.save_item(s, null, c, 'Classic Meal', 'meal', 9000, true, 4, null,
    jsonb_build_array(jsonb_build_object('name','Burger','options',jsonb_build_array(jsonb_build_object('item_id',classic,'price_ore',0))),
                      jsonb_build_object('name','Drink','options',jsonb_build_array(jsonb_build_object('item_id',coke,'price_ore',0)))));
  patty := public.save_ingredient(s, null, 'Patty', 'pcs', 10, 10000, true);
  ched := public.save_ingredient(s, null, 'cheddar', 'g', 1000, 9000, true);
  onion := public.save_ingredient(s, null, 'Onion', 'g', 1000, 1500, true);
  bacon := public.save_ingredient(s, null, 'Bacon', 'g', 1000, 15000, true);
  milk := public.save_ingredient(s, null, 'Milk', 'ml', 1000, 1200, true);
  perform public.set_item_recipe(s, classic, jsonb_build_array(jsonb_build_object('ingredient_id', patty, 'qty', 1),
    jsonb_build_object('ingredient_id', ched, 'qty', 20), jsonb_build_object('ingredient_id', onion, 'qty', 15)));
  perform public.set_item_recipe(s, shake, jsonb_build_array(jsonb_build_object('ingredient_id', milk, 'qty', 200)));
  perform public.set_modifier_recipe(s, (select id from public.modifiers where group_id = g), jsonb_build_array(jsonb_build_object('ingredient_id', bacon, 'qty', 30)));
  insert into t.vars values ('kd_classic', classic), ('kd_shake', shake), ('kd_meal', meal), ('kd_coke', coke),
    ('kd_bacon', (select id::text from public.modifiers where group_id = g));
end $$;
reset role;

-- Shop B: its own Patty and a Classic, sold today; never shows in shop A.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000097b1';
do $$
declare s uuid := '97b00000-0000-0000-0000-000000000001'; c uuid; item uuid; patty uuid;
begin
  perform public.upsert_staff(s, null, 'Cash97b', t.role(s, 'cashier'), '373737', true);
  perform t.unlock(s, 'manager');
  c := public.save_category(s, null, 'Burgers', 1, true);
  item := public.save_item(s, null, c, 'Classic', 'item', 6500, true, 1, null, null);
  patty := public.save_ingredient(s, null, 'Patty', 'pcs', 10, 10000, true);
  perform public.set_item_recipe(s, item, jsonb_build_array(jsonb_build_object('ingredient_id', patty, 'qty', 5)));
  insert into t.vars values ('kd_b_classic', item);
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000097b2';
do $$
declare tok text := (select token from public.start_staff_session_by_code('97b00000-0000-0000-0000-000000000001', '373737')); r jsonb;
begin
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('kd_b_classic'), 'qty', 3)));
  perform public.pay_cash(tok, (r->>'sale_id')::uuid, (r->>'total_ore')::int);
end $$;
reset role;

-- Shop A till: sell, refund, then the kitchen reads and changes the target.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000097a2';
do $$
declare s uuid := '97a00000-0000-0000-0000-000000000001'; cash text; mgr text; r jsonb; sid uuid; shake_sale uuid; j jsonb; v int; n int;
  slot_b uuid := (select id from public.meal_slots where meal_item_id = t.v('kd_meal')::uuid and name = 'Burger');
  slot_d uuid := (select id from public.meal_slots where meal_item_id = t.v('kd_meal')::uuid and name = 'Drink');
begin
  cash := (select token from public.start_staff_session_by_code(s, '171717'));
  mgr := (select token from public.start_staff_session_by_code(s, '272727'));
  -- 2 Classic with Bacon.
  r := public.create_sale(cash, 'eat_in', jsonb_build_array(
    jsonb_build_object('item_id', t.v('kd_classic'), 'qty', 2, 'extras', jsonb_build_array(t.v('kd_bacon')))));
  sid := (r->>'sale_id')::uuid;
  perform public.pay_cash(cash, sid, (r->>'total_ore')::int);
  -- A meal whose Classic has no onion.
  r := public.create_sale(cash, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('kd_meal'), 'qty', 1,
    'choices', jsonb_build_array(jsonb_build_object('slot_id', slot_b, 'item_id', t.v('kd_classic'), 'remove', jsonb_build_array('onion')),
                                 jsonb_build_object('slot_id', slot_d, 'item_id', t.v('kd_coke'))))));
  perform public.pay_cash(cash, (r->>'sale_id')::uuid, (r->>'total_ore')::int);
  -- A shake, fully refunded: Milk disappears.
  r := public.create_sale(cash, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('kd_shake'))));
  shake_sale := (r->>'sale_id')::uuid;
  perform public.pay_cash(cash, shake_sale, (r->>'total_ore')::int);
  perform public.create_refund(cash, shake_sale, '[{"line_no":1,"qty":1}]', 'Spilt', 'cash', t.v('kd_mgr')::uuid, '272727');
  -- Not counted: an unpaid order of 5 Classic.
  perform public.create_sale(cash, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', t.v('kd_classic'), 'qty', 5)));
  -- Refund 1 of the 2 Classic (its Bacon goes with it).
  perform public.create_refund(cash, sid, '[{"line_no":1,"qty":1}]', 'Dropped it', 'cash', t.v('kd_mgr')::uuid, '272727');

  -- A cashier has no Kitchen tick.
  perform t.expect_error(format('select public.kitchen_today(%L)', cash), 'only a manager can use the kitchen screen');
  perform t.expect_error(format('select public.set_kitchen_target(%L, 12)', cash), 'only a manager can use the kitchen screen');
  perform t.expect_error(format('select public.set_kitchen_target(%L, 12)', 'made-up'), 'expired');

  j := public.kitchen_today(mgr);
  if (j->>'target_min')::int <> 10 then raise exception 'target %', j->'target_min'; end if;
  if (select jsonb_agg(jsonb_build_array(u->>'name', u->>'unit', (u->>'qty')::numeric)) from jsonb_array_elements(j->'used') u)
     <> '[["Bacon","g",30],["cheddar","g",40],["Onion","g",15],["Patty","pcs",2]]'::jsonb then
    raise exception 'used %', j->'used'; end if;
  if (select count(*) from jsonb_array_elements(j->'used') u where u->>'ingredient_id' is null) > 0 then raise exception 'ids missing'; end if;
  if jsonb_array_length(j->'items') = 0 then raise exception 'items lost'; end if;

  -- Changing the target: logged once, same value again is not logged, outside 1–120 refused.
  v := public.set_kitchen_target(mgr, 12);
  if v <> 12 or (public.kitchen_today(mgr)->>'target_min')::int <> 12 then raise exception 'target not saved'; end if;
  perform public.set_kitchen_target(mgr, 12);
  perform t.expect_error(format('select public.set_kitchen_target(%L, 0)', mgr), 'the target must be 1 to 120 minutes');
  perform t.expect_error(format('select public.set_kitchen_target(%L, 121)', mgr), 'the target must be 1 to 120 minutes');
  perform t.expect_error(format('select public.set_kitchen_target(%L, null)', mgr), 'the target must be 1 to 120 minutes');
end $$;
reset role;

-- The change was logged once (the same value again is not logged), with who made it.
do $$
declare n int;
begin
  select count(*) into n from public.audit_log where store_id = '97a00000-0000-0000-0000-000000000001' and action = 'kitchen_target';
  if n <> 1 then raise exception 'audit rows %', n; end if;
  if (select details from public.audit_log where store_id = '97a00000-0000-0000-0000-000000000001' and action = 'kitchen_target')
     <> '{"from":10,"to":12}'::jsonb then raise exception 'audit details'; end if;
  if (select staff_id::text from public.audit_log where store_id = '97a00000-0000-0000-0000-000000000001' and action = 'kitchen_target')
     <> t.v('kd_mgr') then raise exception 'audit staff'; end if;
  if (select kitchen_target_min from public.settings where store_id = '97b00000-0000-0000-0000-000000000001') <> 10 then
    raise exception 'other shop changed'; end if;
end $$;

-- Nobody signed out can call it.
set role anon;
select t.expect_error('select public.set_kitchen_target(''x'', 5)', 'permission denied');
reset role;
