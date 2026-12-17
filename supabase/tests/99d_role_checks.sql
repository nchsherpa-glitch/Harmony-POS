-- Every rule checks a tick of the person's role: back office tabs, kitchen, earlier days, approvals, refunds.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-000000000d91','ownerd91@x'), ('00000000-0000-0000-0000-000000000d92','mgrd92@x');
insert into public.stores (id, name) values ('9d000000-0000-0000-0000-000000000001','Check Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('9d000000-0000-0000-0000-000000000001', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('9d000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000d91','owner', now()),
  ('9d000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000d92','manager', now());

-- Owner account: staff, a "Menu only" role, a burger.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000d91';
do $$
declare s uuid := '9d000000-0000-0000-0000-000000000001'; menu_only uuid; c uuid;
begin
  insert into t.vars values ('rc_own', public.upsert_staff(s, null, 'Own D', t.role(s, 'owner'), '404000', true));
  perform t.unlock(s, 'owner');
  menu_only := public.save_role(s, null, 'Menu only', array['bo_menu']);
  insert into t.vars values ('rc_menu_role', menu_only), ('rc_plain_role', public.save_role(s, null, 'Plain', '{}'));
  insert into t.vars values ('rc_mgr', public.upsert_staff(s, null, 'Mgr D', t.role(s, 'manager'), '414100', true));
  insert into t.vars values ('rc_cash', public.upsert_staff(s, null, 'Cash D', t.role(s, 'cashier'), '424200', true));
  insert into t.vars values ('rc_meni', public.upsert_staff(s, null, 'Meni D', menu_only, '434300', true));
  c := public.save_category(s, null, 'Burgers', 1, true);
  insert into t.vars values ('rc_burger', public.save_item(s, null, c, 'Buff', 'item', 8500, true, 1, null, null));
end $$;
reset role;

-- A tab tick opens only that tab.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000d92';
do $$
declare s uuid := '9d000000-0000-0000-0000-000000000001'; tok text;
begin
  tok := (select token from public.start_staff_session_by_code(s, '434300'));
  perform public.open_back_office(tok);
  perform public.save_category(s, null, 'Sides', 2, true);
  perform t.expect_error(format('select public.save_discount(%L, null, %L, %L, 10, %L, true)', s, 'Ten', 'percent', 'order'), 'not allowed');
  perform t.expect_error(format('select public.order_history(%L, current_date, current_date, %L, 0)', s, '{}'), 'not allowed');
  perform t.expect_error(format('select public.upsert_staff(%L, %L, %L, %L, null, true)', s, t.v('rc_cash'), 'Cash D', t.role(s, 'cashier')), 'not allowed');
end $$;
reset role;

-- The owner takes the Menu tick away: the back office already open on the other till stops at the next action.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000d91';
do $$
declare s uuid := '9d000000-0000-0000-0000-000000000001';
begin
  perform public.open_back_office((select token from public.start_staff_session_by_code(s, '404000')));
  perform public.save_role(s, t.v('rc_menu_role')::uuid, 'Menu only', '{}');
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000d92';
select t.expect_error($q$select public.save_category('9d000000-0000-0000-0000-000000000001', null, 'Dips', 3, true)$q$, 'not allowed');
reset role;

-- With an active Owner, a Manager role without the Staff tick never reopens the back office without a code.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000d91';
do $$
declare s uuid := '9d000000-0000-0000-0000-000000000001'; m uuid := t.role(s, 'manager');
begin
  perform public.open_back_office((select token from public.start_staff_session_by_code(s, '404000')));
  perform public.save_role(s, m, 'Manager', array['orders_today','approve','kitchen','bo_menu']);
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000d92';
do $$
declare s uuid := '9d000000-0000-0000-0000-000000000001';
begin
  perform public.start_staff_session_by_code(s, '424200');  -- a new sign-in closes any back office on this till
  perform t.expect_error(format('select public.save_category(%L, null, %L, 4, true)', s, 'Dips'), 'not allowed');
  -- The manager still opens the back office with the Menu tick, and only Menu.
  perform public.open_back_office((select token from public.start_staff_session_by_code(s, '414100')));
  perform public.save_category(s, null, 'Dips', 4, true);
  perform t.expect_error(format('select public.upsert_staff(%L, %L, %L, %L, null, true)', s, t.v('rc_cash'), 'Cash D', t.role(s, 'cashier')), 'not allowed');
end $$;
reset role;

-- Till rules: back office, kitchen screen, earlier days, today's orders.
insert into t.vars values ('rc_today', private.business_day_at('9d000000-0000-0000-0000-000000000001', now()));
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000d92';
do $$
declare s uuid := '9d000000-0000-0000-0000-000000000001'; tok text;
begin
  tok := (select token from public.start_staff_session_by_code(s, '424200'));
  insert into t.vars values ('rc_cash_tok', tok);
  perform t.expect_error(format('select public.open_back_office(%L)', tok), 'only a manager or the owner can open the back office');
  perform t.expect_error(format('select public.kitchen_today(%L)', tok), 'only a manager can use the kitchen screen');
  perform t.expect_error(format('select public.till_orders(%L, %L)', tok, t.v('rc_today')::date - 1), 'only a manager can look at earlier days');
  perform public.till_orders(tok, t.v('rc_today')::date);
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000d91';
do $$
declare s uuid := '9d000000-0000-0000-0000-000000000001';
begin
  perform public.open_back_office((select token from public.start_staff_session_by_code(s, '404000')));
  perform public.save_role(s, t.role(s, 'cashier'), 'Cashier', array['orders_today','orders_past','kitchen']);
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000d92';
do $$
declare tok text := t.v('rc_cash_tok');
begin
  perform public.kitchen_today(tok);
  perform public.till_orders(tok, t.v('rc_today')::date - 1);
end $$;
reset role;

-- Refunds: approver needs the Approve tick; "refund without a PIN" only with refund_self.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000d92';
do $$
declare s uuid := '9d000000-0000-0000-0000-000000000001'; tok text; r jsonb; sale uuid; rf jsonb;
begin
  tok := (select token from public.start_staff_session_by_code(s, '424200'));
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', t.v('rc_burger'))));
  sale := (r->>'sale_id')::uuid; perform public.pay_cash(tok, sale, 8500);
  rf := public.create_refund(tok, sale, '[{"line_no":1,"qty":1}]'::jsonb, 'Cold', 'cash', null, null);
  if rf->>'reason' <> 'not_manager' then raise exception 'no approver and no refund_self: %', rf; end if;
  rf := public.create_refund(tok, sale, '[{"line_no":1,"qty":1}]'::jsonb, 'Cold', 'cash', t.v('rc_meni')::uuid, '434300');
  if rf->>'reason' <> 'not_manager' then raise exception 'Menu only cannot approve: %', rf; end if;
  insert into t.vars values ('rc_sale', sale);
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000d91';
do $$
declare s uuid := '9d000000-0000-0000-0000-000000000001';
begin
  perform public.open_back_office((select token from public.start_staff_session_by_code(s, '404000')));
  perform public.save_role(s, t.role(s, 'cashier'), 'Cashier', array['orders_today','refund_self']);
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000d92';
do $$
declare s uuid := '9d000000-0000-0000-0000-000000000001'; tok text; rf jsonb; z jsonb;
begin
  tok := (select token from public.start_staff_session_by_code(s, '424200'));
  rf := public.create_refund(tok, t.v('rc_sale')::uuid, '[{"line_no":1,"qty":1}]'::jsonb, 'Cold', 'cash', null, null);
  if not (rf->>'ok')::boolean then raise exception 'refund_self should refund without a PIN: %', rf; end if;
  -- Closing the day: Menu only is no approver.
  z := public.close_day(tok, 0, 0, 'Test close', t.v('rc_meni')::uuid, '434300', 0);
  if z->>'reason' <> 'not_manager' then raise exception 'Menu only cannot approve the close: %', z; end if;
end $$;
reset role;
do $$
begin
  if (select approved_by from t.refunds where original_sale_id = t.v('rc_sale')::uuid) <> t.v('rc_cash')::uuid then
    raise exception 'a refund without a PIN records the person as approver'; end if;
end $$;

-- Someone with no ticks at all still sells, but sees no order list.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000d91';
do $$
declare s uuid := '9d000000-0000-0000-0000-000000000001';
begin
  perform public.open_back_office((select token from public.start_staff_session_by_code(s, '404000')));
  perform public.upsert_staff(s, t.v('rc_cash')::uuid, 'Cash D', t.v('rc_plain_role')::uuid, null, true);
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000d92';
do $$
declare s uuid := '9d000000-0000-0000-0000-000000000001'; tok text;
begin
  tok := (select token from public.start_staff_session_by_code(s, '424200'));
  perform t.expect_error(format('select public.till_orders(%L, %L)', tok, t.v('rc_today')), 'not allowed');
  perform public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('rc_burger'))));
end $$;
reset role;

-- No rule is left on the old fixed roles.
do $$
declare bad text;
begin
  select string_agg(p.proname, ', ') into bad from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.prokind = 'f' and pg_get_functiondef(p.oid) like '%is_store_admin(%'
    and p.proname not in ('add_member', 'save_settings', 'save_role', 'delete_role', 'set_online_slot_max', 'set_look');
  if bad is not null then raise exception 'still on is_store_admin: %', bad; end if;
  select string_agg(p.proname, ', ') into bad from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.prokind = 'f'
    and pg_get_functiondef(p.oid) ~ $r$role (not )?in \('(manager|owner)', ?'(manager|owner)'\)|role = 'cashier'$r$;
  if bad is not null then raise exception 'still on fixed roles: %', bad; end if;
end $$;
