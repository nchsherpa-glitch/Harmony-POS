-- Step 2 tests: menu security and rules. Each check raises an error (= FAIL) if the rule is broken.
\set ON_ERROR_STOP 1
create schema if not exists t;
create or replace function t.expect_error(p_sql text, p_pattern text) returns void language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if sqlerrm !~* p_pattern then raise exception 'expected error like "%" but got "%"', p_pattern, sqlerrm; end if;
    return;
  end;
  raise exception 'expected error like "%" but the statement succeeded: %', p_pattern, p_sql;
end $$;
grant usage on schema t to authenticated, anon;
-- The tests check results in the order tables, which the app may no longer read directly: read-only copies for the tests.
create view t.sales as select * from public.sales;
create view t.sale_lines as select * from public.sale_lines;
create view t.payments as select * from public.payments;
create view t.sale_discounts as select * from public.sale_discounts;
create view t.refunds as select * from public.refunds;
create view t.z_reports as select * from public.z_reports;
grant select on t.sales, t.sale_lines, t.payments, t.sale_discounts, t.refunds, t.z_reports to authenticated, anon;
grant execute on function t.expect_error(text, text) to authenticated, anon;
-- Opens the back office for the current account, as a manager/owner code would (open_back_office).
-- The unlock names an active staff member of that role (or any manager/owner); call again after adding staff.
create or replace function t.unlock(p_store uuid, p_role text) returns void language sql security definer as $$
  insert into private.back_office_access (store_id, user_id, staff_id, role, expires_at)
  values (p_store, auth.uid(), (select id from public.staff where store_id = p_store and active and role in ('manager','owner')
    order by (role = p_role) desc, created_at limit 1), p_role, now() + interval '2 hours')
  on conflict (store_id, user_id) do update set staff_id = excluded.staff_id, role = excluded.role, expires_at = excluded.expires_at $$;
grant execute on function t.unlock(uuid, text) to authenticated;
-- Same for every shop where the current account is owner or manager (used by the older test files).
create or replace function t.unlock_all() returns void language sql security definer as $$
  insert into private.back_office_access (store_id, user_id, staff_id, role, expires_at)
  select sm.store_id, sm.user_id, (select id from public.staff st where st.store_id = sm.store_id and st.active
    and st.role in ('manager','owner') order by (st.role = sm.role) desc, st.created_at limit 1), sm.role, now() + interval '2 hours'
  from public.store_members sm
  where sm.user_id = auth.uid() and sm.role in ('owner','manager')
  on conflict (store_id, user_id) do update set staff_id = excluded.staff_id, role = excluded.role, expires_at = excluded.expires_at $$;
grant execute on function t.unlock_all() to authenticated;

-- The shop's seeded role for an old level word ('cashier' / 'manager' / 'owner'), for tests that add staff.
create or replace function t.role(p_store uuid, p_level text) returns uuid language sql stable security definer as $$
  select r.id from public.roles r where r.store_id = p_store
    and case lower(p_level) when 'owner' then r.kind = 'owner' else r.kind = 'custom' and lower(r.name) = lower(p_level) end $$;
grant execute on function t.role(uuid, text) to authenticated;

-- Fixtures (as superuser): one store, accounts with each role, an outsider, and a second store.
insert into auth.users values
  ('00000000-0000-0000-0000-00000000000a','owner@x'), ('00000000-0000-0000-0000-00000000000b','mgr@x'),
  ('00000000-0000-0000-0000-00000000000c','till@x'), ('00000000-0000-0000-0000-00000000000d','out@x');
insert into public.stores (id, name) values ('10000000-0000-0000-0000-000000000001','Burger DK'),
                                           ('10000000-0000-0000-0000-000000000002','Other');
insert into public.store_members values
  ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000a','owner', now()),
  ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000b','manager', now()),
  ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000c','till', now()),
  ('10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-00000000000d','owner', now());
insert into public.menu_categories (id, store_id, name) values
  ('20000000-0000-0000-0000-0000000000ff','10000000-0000-0000-0000-000000000002','Foreign');

-- ===== Manager builds a menu =====
set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000000b'; select t.unlock_all();
do $$
declare s uuid := '10000000-0000-0000-0000-000000000001'; c_burg uuid; c_side uuid; c_meal uuid; g uuid;
        burger uuid; fries uuid; coke uuid; meal uuid; m_cheese uuid; n int;
begin
  c_burg := public.save_category(s, null, 'Burgers', 1, true);
  c_side := public.save_category(s, null, 'Sides', 2, true);
  c_meal := public.save_category(s, null, 'Meals', 3, true);
  g := public.save_modifier_group(s, null, 'Extras', null,
        '[{"name":"Cheese","price_ore":500},{"name":"Bacon","price_ore":1000},{"name":"No onion","price_ore":0}]'::jsonb);
  burger := public.save_item(s, null, c_burg, 'Classic Burger', 'item', 6500, true, 1, array[g], null);
  fries := public.save_item(s, null, c_side, 'Fries', 'item', 3000, true, 1, null, null);
  coke := public.save_item(s, null, c_side, 'Coke', 'item', 2500, true, 2, null, null);
  meal := public.save_item(s, null, c_meal, 'Burger Meal', 'meal', 9900, true, 1, null,
    jsonb_build_array(
      jsonb_build_object('name','Burger','options', jsonb_build_array(jsonb_build_object('item_id', burger,'price_ore',0))),
      jsonb_build_object('name','Side','options', jsonb_build_array(jsonb_build_object('item_id', fries,'price_ore',0))),
      jsonb_build_object('name','Drink','options', jsonb_build_array(jsonb_build_object('item_id', coke,'price_ore',500)))));

  select count(*) into n from public.meal_slots where meal_item_id = meal;
  if n <> 3 then raise exception 'meal should have 3 steps, has %', n; end if;
  select count(*) into n from public.item_modifier_groups where item_id = burger;
  if n <> 1 then raise exception 'burger should have extras linked'; end if;

  -- Editing the extras list: leaving out "Bacon" switches it off rather than deleting it.
  select id into m_cheese from public.modifiers where group_id = g and name = 'Cheese';
  perform public.save_modifier_group(s, g, 'Extras', null,
        jsonb_build_array(jsonb_build_object('id', m_cheese, 'name', 'Cheese', 'price_ore', 600)));
  if (select price_ore from public.modifiers where id = m_cheese) <> 600 then raise exception 'cheese price not updated'; end if;
  if (select active from public.modifiers where group_id = g and name = 'Bacon') then raise exception 'bacon should be off'; end if;
  if (select count(*) from public.modifiers where group_id = g) <> 3 then raise exception 'extras must never be deleted'; end if;

  -- Sold out toggle
  perform public.set_item_active(s, fries, false);
  if (select active from public.menu_items where id = fries) then raise exception 'fries should be sold out'; end if;

  -- Rules
  perform t.expect_error(format('select public.save_item(%L, null, %L, %L, %L, 100, true, 1, null, null)', s, c_meal, 'Empty meal', 'meal'),
                         'at least one choice step');
  perform t.expect_error(format('select public.save_item(%L, null, %L, %L, %L, 100, true, 1, null, %L::jsonb)', s, c_meal, 'Meal in meal', 'meal',
                         jsonb_build_array(jsonb_build_object('name','X','options', jsonb_build_array(jsonb_build_object('item_id', meal))))),
                         'normal menu items');
  perform t.expect_error(format('select public.save_item(%L, null, %L, %L, %L, 100, true, 1, null, null)', s,
                         '20000000-0000-0000-0000-0000000000ff', 'Sneaky', 'item'), 'category not found');
  perform t.expect_error(format('select public.save_item(%L, null, %L, %L, %L, -5, true, 1, null, null)', s, c_burg, 'Negative', 'item'),
                         'check constraint');
  -- No direct writes, even for a manager.
  perform t.expect_error(format('insert into public.menu_items (store_id, category_id, name, price_ore) values (%L, %L, %L, 1)', s, c_burg, 'x'),
                         'permission denied');
  perform t.expect_error('update public.menu_items set price_ore = 1', 'permission denied');
  perform t.expect_error('delete from public.modifiers', 'permission denied');
end $$;
reset role;

-- ===== Till account: can read the menu, cannot change it =====
set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000000c'; select t.unlock_all();
do $$ begin
  if (select count(*) from public.menu_items) <> 4 then raise exception 'till should see the 4 items of its store'; end if;
  if (select count(*) from public.menu_categories) <> 3 then raise exception 'till must not see other stores'' categories'; end if;
  perform t.expect_error($q$select public.save_category('10000000-0000-0000-0000-000000000001', null, 'Hack', 0, true)$q$, 'not allowed');
end $$;
reset role;

-- ===== Outsider (owner of another store): sees nothing, changes nothing =====
set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000000d'; select t.unlock_all();
do $$ begin
  if (select count(*) from public.menu_items) <> 0 then raise exception 'outsider must not see the menu'; end if;
  if (select count(*) from public.modifiers) <> 0 then raise exception 'outsider must not see extras'; end if;
  if (select count(*) from public.meal_slot_options) <> 0 then raise exception 'outsider must not see meal options'; end if;
  perform t.expect_error($q$select public.save_category('10000000-0000-0000-0000-000000000001', null, 'Hack', 0, true)$q$, 'not allowed');
end $$;
reset role;

-- ===== Not signed in =====
set role anon;
do $$ begin
  perform t.expect_error('select count(*) from public.menu_items', 'permission denied');
  perform t.expect_error($q$select public.save_category('10000000-0000-0000-0000-000000000001', null, 'Hack', 0, true)$q$, 'permission denied');
end $$;
reset role;

-- Every change is in the activity log.
do $$ begin
  if (select count(*) from public.audit_log where action in ('category_saved','extras_saved','menu_item_saved','item_sold_out')) < 8 then
    raise exception 'menu changes should be logged';
  end if;
end $$;
