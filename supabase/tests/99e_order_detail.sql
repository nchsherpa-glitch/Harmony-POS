-- Order details are read only through public.order_detail, which checks the person's role.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-000000000e91','ownere91@x'), ('00000000-0000-0000-0000-000000000e92','tille92@x');
insert into public.stores (id, name) values ('9e000000-0000-0000-0000-000000000001','Detail Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('9e000000-0000-0000-0000-000000000001', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('9e000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000e91','owner', now()),
  ('9e000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000e92','till', now());

-- Owner: staff (an owner, a cashier, a "Plain" person with no ticks), a burger.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000e91';
do $$
declare s uuid := '9e000000-0000-0000-0000-000000000001'; c uuid;
begin
  insert into t.vars values ('od_own', public.upsert_staff(s, null, 'Own E', t.role(s, 'owner'), '505000', true));
  perform t.unlock(s, 'owner');
  insert into t.vars values ('od_cash', public.upsert_staff(s, null, 'Cash E', t.role(s, 'cashier'), '525200', true));
  insert into t.vars values ('od_plain', public.upsert_staff(s, null, 'Plain E', public.save_role(s, null, 'Plain', '{}'), '535300', true));
  c := public.save_category(s, null, 'Burgers', 1, true);
  insert into t.vars values ('od_burger', public.save_item(s, null, c, 'Buff', 'item', 8500, true, 1, null, null));
end $$;
reset role;

-- On the till: the Plain person and the cashier each sell a burger; a third becomes yesterday's.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000e92';
do $$
declare s uuid := '9e000000-0000-0000-0000-000000000001'; tok text; r jsonb; d jsonb;
begin
  tok := (select token from public.start_staff_session_by_code(s, '525200'));
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', t.v('od_burger'))));
  perform public.pay_cash(tok, (r->>'sale_id')::uuid, 8500);
  insert into t.vars values ('od_sale_cash', r->>'sale_id');
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', t.v('od_burger'))));
  perform public.pay_cash(tok, (r->>'sale_id')::uuid, 8500);
  insert into t.vars values ('od_sale_old', r->>'sale_id');

  -- The Plain person (no order ticks) prints the receipt of the sale they just took.
  tok := (select token from public.start_staff_session_by_code(s, '535300'));
  insert into t.vars values ('od_ptok', tok);
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('od_burger'))));
  perform public.pay_cash(tok, (r->>'sale_id')::uuid, 10000);
  insert into t.vars values ('od_sale_plain', r->>'sale_id');
  d := public.order_detail(s, (r->>'sale_id')::uuid, tok);
  if (d->'sale'->>'total_ore')::int <> 8500 or jsonb_array_length(d->'lines') <> 1
     or (d->'payments'->0->>'tendered_ore')::int <> 10000 then raise exception 'own sale detail: %', d; end if;
  -- ...but not a colleague's sale.
  perform t.expect_error(format('select public.order_detail(%L, %L, %L)', s, t.v('od_sale_cash'), tok), 'not allowed');

  -- The till account cannot read the order tables directly any more.
  perform t.expect_error('select count(*) from public.sales', 'permission denied');
  perform t.expect_error('select count(*) from public.sale_lines', 'permission denied');
  perform t.expect_error('select count(*) from public.payments', 'permission denied');
  perform t.expect_error('select count(*) from public.refunds', 'permission denied');
  perform t.expect_error('select count(*) from public.sale_discounts', 'permission denied');
end $$;
reset role;

alter table public.sales disable trigger sales_guard;
update public.sales set business_day = business_day - 1 where id = t.v('od_sale_old')::uuid;
alter table public.sales enable trigger sales_guard;

set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000e92';
do $$
declare s uuid := '9e000000-0000-0000-0000-000000000001'; tok text; d jsonb;
begin
  -- A cashier (today's orders) reads today's order, but not yesterday's.
  tok := (select token from public.start_staff_session_by_code(s, '525200'));
  d := public.order_detail(s, t.v('od_sale_plain')::uuid, tok);
  if d->'sale'->>'id' <> t.v('od_sale_plain') then raise exception 'cashier today: %', d; end if;
  perform t.expect_error(format('select public.order_detail(%L, %L, %L)', s, t.v('od_sale_old'), tok), 'not allowed');
  -- An unknown order.
  perform t.expect_error(format('select public.order_detail(%L, %L, %L)', s, gen_random_uuid(), tok), 'order not found');
  -- Without a token: the till account has no back office.
  perform t.expect_error(format('select public.order_detail(%L, %L)', s, t.v('od_sale_old')), 'not allowed');
end $$;
reset role;

-- The owner's account: without an open back office, not allowed; with the owner's code, any day, without a token.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000e91';
do $$
declare s uuid := '9e000000-0000-0000-0000-000000000001'; d jsonb;
begin
  perform public.start_staff_session_by_code(s, '525200');  -- a new sign-in closes the back office
  perform t.expect_error(format('select public.order_detail(%L, %L)', s, t.v('od_sale_old')), 'not allowed');
  perform public.open_back_office((select token from public.start_staff_session_by_code(s, '505000')));
  d := public.order_detail(s, t.v('od_sale_old')::uuid);
  if d->'sale'->>'id' <> t.v('od_sale_old') or jsonb_typeof(d->'refunds') <> 'array' then raise exception 'back office: %', d; end if;
end $$;
reset role;

-- Another shop's account sees nothing.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000d91';
select t.expect_error(format('select public.order_detail(%L, %L)', '9e000000-0000-0000-0000-000000000001', t.v('od_sale_old')), 'not allowed');
reset role;
