-- Roles the owner can change: seeded roles, staff get a role, only the owner edits roles, sign-in returns permissions.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-000000000c91','ownerc91@x'), ('00000000-0000-0000-0000-000000000c92','mgrc92@x');
insert into public.stores (id, name) values ('9c000000-0000-0000-0000-000000000001','Role Shop'), ('9c000000-0000-0000-0000-000000000002','Other Role Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values
  ('9c000000-0000-0000-0000-000000000001', 25, 'Europe/Copenhagen', 'DKK'), ('9c000000-0000-0000-0000-000000000002', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('9c000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000c91','owner', now()),
  ('9c000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000c92','manager', now());

-- The permission list, in order.
do $$
begin
  if private.perm_keys() <> array['orders_today','orders_past','refund_self','approve','kitchen','bo_menu','bo_ingredients',
       'bo_discounts','bo_giftcards','bo_card','bo_reports','bo_history','bo_staff','online'] then raise exception 'perm_keys wrong'; end if;
end $$;

-- Every shop starts with Owner, Manager and Cashier, ticked as the app worked before.
do $$
declare s uuid := '9c000000-0000-0000-0000-000000000001'; r record;
begin
  if (select string_agg(name || ':' || kind, ',' order by sort) from public.roles where store_id = s) <> 'Owner:owner,Manager:custom,Cashier:custom' then
    raise exception 'seeded roles wrong: %', (select string_agg(name, ',' order by sort) from public.roles where store_id = s); end if;
  select * into r from public.roles where store_id = s and name = 'Owner';
  if r.perms <> private.perm_keys() then raise exception 'owner perms'; end if;
  select * into r from public.roles where store_id = s and name = 'Manager';
  if r.perms <> array_remove(array_remove(private.perm_keys(), 'refund_self'), 'online') then raise exception 'manager perms %', r.perms; end if;
  select * into r from public.roles where store_id = s and name = 'Cashier';
  if r.perms <> array['orders_today'] then raise exception 'cashier perms %', r.perms; end if;
end $$;

-- Staff added the old way (straight into the table) get the matching seeded role; staff.role is unchanged.
insert into public.staff (id, store_id, display_name, role) values
  ('9c000000-0000-0000-0000-0000000000a1', '9c000000-0000-0000-0000-000000000001', 'Raw Cash', 'cashier'),
  ('9c000000-0000-0000-0000-0000000000a2', '9c000000-0000-0000-0000-000000000001', 'Raw Mgr', 'manager');
do $$
begin
  if (select r.name || '/' || st.role from public.staff st join public.roles r on r.id = st.role_id where st.display_name = 'Raw Cash') <> 'Cashier/cashier'
     or (select r.name || '/' || st.role from public.staff st join public.roles r on r.id = st.role_id where st.display_name = 'Raw Mgr') <> 'Manager/manager' then
    raise exception 'raw staff did not get the seeded roles'; end if;
end $$;

set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000c91';
do $$
declare s uuid := '9c000000-0000-0000-0000-000000000001'; o uuid := '9c000000-0000-0000-0000-000000000002';
  cashier uuid; manager uuid; owner uuid; lead uuid; spare uuid; pat uuid; mo uuid; x record;
  allk text[] := array['orders_today','orders_past','refund_self','approve','kitchen','bo_menu','bo_ingredients','bo_discounts','bo_giftcards','bo_card','bo_reports','bo_history','bo_staff','online'];
begin
  cashier := (select id from public.roles where store_id = s and name = 'Cashier');
  manager := (select id from public.roles where store_id = s and name = 'Manager');
  owner := (select id from public.roles where store_id = s and name = 'Owner');
  perform t.unlock(s, 'owner');  -- the shop already has a manager (Raw Mgr), so the back office needs a code
  mo := public.upsert_staff(s, null, 'Own C', owner, '919100', true);
  perform t.unlock(s, 'owner');
  perform public.upsert_staff(s, null, 'Mgr C', manager, '929200', true);
  pat := public.upsert_staff(s, null, 'Pat C', cashier, '939300', true);
  insert into t.vars values ('c_pat', pat), ('c_cashier', cashier), ('c_manager', manager), ('c_owner', owner);

  -- A new role; its people get a derived level that follows the ticks.
  lead := public.save_role(s, null, '  Shift lead ', array['bo_history','orders_today']);
  if (select name || ':' || kind || ':' || array_to_string(perms, ',') from public.roles where id = lead) <> 'Shift lead:custom:orders_today,bo_history' then
    raise exception 'saved role wrong: %', (select perms from public.roles where id = lead); end if;
  if (select sort from public.roles where id = lead) <> 3 then raise exception 'new role goes last'; end if;
  perform public.upsert_staff(s, pat, 'Pat C', lead, null, true);
  if (select role from public.staff where id = pat) <> 'manager' then raise exception 'lead should derive manager'; end if;
  perform public.save_role(s, lead, 'Shift lead', array['orders_today']);
  if (select role from public.staff where id = pat) <> 'cashier' then raise exception 'unticked lead should derive cashier'; end if;
  if (select count(*) from public.audit_log where store_id = s and action = 'role_saved' and entity_id = lead::text) <> 2 then raise exception 'role audit'; end if;

  -- Errors.
  perform t.expect_error(format('select public.save_role(%L, null, %L, %L)', s, 'cashier ', '{}'), 'a role with that name already exists');
  perform t.expect_error(format('select public.save_role(%L, %L, %L, %L)', s, lead, 'MANAGER', '{}'), 'a role with that name already exists');
  perform t.expect_error(format('select public.save_role(%L, null, %L, %L)', s, '  ', '{}'), 'a role needs a name');
  perform t.expect_error(format('select public.save_role(%L, null, %L, %L)', s, repeat('x', 31), '{}'), 'a role name can be at most 30 letters');
  perform t.expect_error(format('select public.save_role(%L, null, %L, %L)', s, 'Flyer', '{fly}'), 'unknown permission');
  perform t.expect_error(format('select public.save_role(%L, %L, %L, %L)', s, owner, 'Boss', '{}'), 'the owner role cannot be changed');
  perform t.expect_error(format('select public.delete_role(%L, %L)', s, owner), 'the owner role cannot be changed');
  perform t.expect_error(format('select public.delete_role(%L, %L)', s, lead), 'that role is still given to someone');
  perform t.expect_error(format('select public.save_role(%L, %L, %L, %L)', s, gen_random_uuid(), 'Ghost', '{}'), 'role not found');
  perform t.expect_error(format('select public.upsert_staff(%L, %L, %L, %L, null, true)', s, pat, 'Pat C',
    (select id from public.roles where store_id = o and name = 'Cashier')), 'role not found');

  -- A role nobody has can go.
  spare := public.save_role(s, null, 'Spare', null);
  if (select perms from public.roles where id = spare) <> '{}'::text[] then raise exception 'null perms should be empty'; end if;
  perform public.delete_role(s, spare);
  if exists (select 1 from public.roles where id = spare) then raise exception 'role not deleted'; end if;
  if (select count(*) from public.audit_log where store_id = s and action = 'role_deleted' and entity_id = spare::text) <> 1 then raise exception 'delete audit'; end if;

  -- Sign-in hands back the person's ticks (the owner gets all of them). Raw Cash has no code: the PIN route.
  select * into x from public.start_staff_session('9c000000-0000-0000-0000-0000000000a1', '000000');
  if x.ok or x.member_perms is not null then raise exception 'failed sign-in must not hand back ticks'; end if;
  select * into x from public.start_staff_session_by_code(s, '929200');
  if not x.ok or x.member_perms <> array_remove(array_remove(allk, 'refund_self'), 'online') or x.member_role <> 'manager' then raise exception 'manager sign-in perms %', x.member_perms; end if;
  select * into x from public.start_staff_session_by_code(s, '919100');
  if x.member_perms <> allk then raise exception 'owner sign-in perms'; end if;
end $$;
reset role;

-- A manager with the back office open may give people roles, but may not change the roles themselves.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000c92';
do $$
declare s uuid := '9c000000-0000-0000-0000-000000000001'; x record;
begin
  perform t.unlock(s, 'manager');
  perform public.upsert_staff(s, t.v('c_pat')::uuid, 'Pat C', t.v('c_cashier')::uuid, null, true);
  perform t.expect_error(format('select public.save_role(%L, null, %L, %L)', s, 'Sneaky', '{bo_staff}'), 'only the owner can change roles');
  perform t.expect_error(format('select public.delete_role(%L, %L)', s, (select id from public.roles where store_id = s and name = 'Shift lead')), 'only the owner can change roles');
  perform t.expect_error(format('select public.upsert_staff(%L, %L, %L, %L, null, true)', s, t.v('c_pat'), 'Pat C', t.v('c_owner')), 'only the owner can assign the owner role');
  select * into x from public.start_staff_session_by_code(s, '939300');
  if not x.ok or x.member_perms <> array['orders_today'] then raise exception 'code sign-in perms %', x.member_perms; end if;
  -- Roles are readable (not secret), each shop's own.
  if (select count(*) from public.roles where store_id = s) <> 4 then raise exception 'manager should read roles'; end if;
  if exists (select 1 from public.roles where store_id <> s) then raise exception 'other shop roles visible'; end if;
end $$;
reset role;

do $$
begin
  if has_table_privilege('anon', 'public.roles', 'select') or has_table_privilege('authenticated', 'public.roles', 'insert, update, delete')
    then raise exception 'roles table rights too wide'; end if;
  if has_function_privilege('anon', 'public.save_role(uuid,uuid,text,text[])', 'execute')
     or has_function_privilege('anon', 'public.delete_role(uuid,uuid)', 'execute') then raise exception 'anon can change roles'; end if;
  if not has_column_privilege('authenticated', 'public.staff', 'role_id', 'select') then raise exception 'role_id not readable'; end if;
  if has_column_privilege('authenticated', 'public.staff', 'pin_hash', 'select') then raise exception 'pin_hash readable'; end if;
  if exists (select 1 from pg_proc where proname = 'upsert_staff' and pg_get_function_identity_arguments(oid) like '%p_role text%') then
    raise exception 'old upsert_staff still there'; end if;
end $$;
