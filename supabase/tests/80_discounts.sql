-- Part 2 tests: ready-made discounts, vouchers, manager approval for custom discounts, orders with discounts.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-0000000000a8','owner80@x'), ('00000000-0000-0000-0000-0000000000b8','till80@x'),
  ('00000000-0000-0000-0000-0000000000c8','owner81@x');
insert into public.stores (id, name) values ('80000000-0000-0000-0000-000000000008','Discount Shop'), ('80000000-0000-0000-0000-000000000009','Other Discount Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('80000000-0000-0000-0000-000000000008', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('80000000-0000-0000-0000-000000000008','00000000-0000-0000-0000-0000000000a8','owner', now()),
  ('80000000-0000-0000-0000-000000000008','00000000-0000-0000-0000-0000000000b8','till', now()),
  ('80000000-0000-0000-0000-000000000009','00000000-0000-0000-0000-0000000000c8','owner', now());
create function t.v(p_k text) returns text language sql stable as $$ select v from t.vars where k = p_k $$;
grant execute on function t.v(text) to authenticated;

-- Owner: staff, menu, and the first discounts.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000a8';
do $$
declare s uuid := '80000000-0000-0000-0000-000000000008'; c uuid; g uuid; r jsonb;
begin
  insert into t.vars values ('d_cash', public.upsert_staff(s, null, 'Cash8', 'cashier', '181818', true));
  insert into t.vars values ('d_mgr', public.upsert_staff(s, null, 'Mgr8', 'manager', '282828', true));
  -- First-time setup is over now that a manager exists: discounts need the back office open.
  perform t.expect_error(format('select public.save_discount(%L, null, %L, %L, 10, %L, true)', s, 'Student', 'percent', 'order'), 'not allowed');
  perform t.unlock(s, 'manager');
  c := public.save_category(s, null, 'Food', 1, true);
  g := public.save_modifier_group(s, null, 'Extras', null, '[{"name":"Cheese","price_ore":500}]'::jsonb);
  insert into t.vars values ('d_burger', public.save_item(s, null, c, 'Burger', 'item', 6500, true, 1, array[g], null));
  insert into t.vars values ('d_fries', public.save_item(s, null, c, 'Fries', 'item', 3000, true, 2, null, null));
  insert into t.vars values ('d_coke', public.save_item(s, null, c, 'Coke', 'item', 2500, true, 3, null, null));
  insert into t.vars values ('d_cheese', (select id::text from public.modifiers where group_id = g));
  insert into t.vars values ('d_student', public.save_discount(s, null, 'Student', 'percent', 10, 'order', true));
  insert into t.vars values ('d_cold', public.save_discount(s, null, 'Cold food', 'amount', 1000, 'item', true));
  insert into t.vars values ('d_off', public.save_discount(s, null, 'Old deal', 'amount', 500, 'order', false));
  perform t.expect_error(format('select public.save_discount(%L, null, %L, %L, 101, %L, true)', s, 'Too much', 'percent', 'order'), 'a percent discount is 1 to 100');
  perform t.expect_error(format('select public.save_discount(%L, null, %L, %L, 0, %L, true)', s, 'Nothing', 'amount', 'order'), 'a discount amount must be between');
  perform t.expect_error(format('select public.save_discount(%L, null, %L, %L, 1000001, %L, true)', s, 'Huge', 'amount', 'order'), 'a discount amount must be between');
  perform t.expect_error(format('select public.save_discount(%L, null, %L, %L, 10, %L, true)', s, '', 'percent', 'order'), 'name');
  -- Vouchers: the code is made by the shop system and shown once.
  r := public.save_voucher(s, null, 'Welcome 50', 'amount', 5000, 1, current_date + 30, true);
  if r->>'code' !~ '^HV-[2-9A-HJKMNP-Z]{4}-[2-9A-HJKMNP-Z]{4}$' then raise exception 'bad voucher code %', r; end if;
  insert into t.vars values ('d_v50', r->>'id'), ('d_v50_code', r->>'code');
  if public.voucher_code(s, (r->>'id')::uuid) <> r->>'code' then raise exception 'voucher_code differs'; end if;
  r := public.save_voucher(s, null, 'Party 20', 'percent', 20, null, current_date + 30, true);
  insert into t.vars values ('d_v20', r->>'id'), ('d_v20_code', r->>'code');
  r := public.save_voucher(s, null, 'Old', 'amount', 1000, null, current_date - 1, true);
  insert into t.vars values ('d_vold_code', r->>'code');
  r := public.save_voucher(s, null, 'Off', 'amount', 1000, null, current_date + 30, false);
  insert into t.vars values ('d_voff_code', r->>'code');
  -- Renaming keeps the code; the value can't change once made.
  r := public.save_voucher(s, (t.v('d_v20'))::uuid, 'Party 20%', 'percent', 20, null, current_date + 30, true);
  if r ? 'code' and r->>'code' is not null then raise exception 'editing must not show a code again'; end if;
  perform t.expect_error(format('select public.save_voucher(%L, %L, %L, %L, 30, null, current_date + 30, true)', s, t.v('d_v20'), 'Party', 'percent'),
    'make a new voucher to change its value');
  if (select count(*) from public.vouchers where store_id = s) <> 4 then raise exception 'vouchers not readable by managers'; end if;
  if (select code_last4 from public.vouchers where id = t.v('d_v50')::uuid) <> right(t.v('d_v50_code'), 4) then raise exception 'last 4 wrong'; end if;
  perform t.expect_error('select code from private.voucher_codes', 'permission denied');
  perform t.expect_error('select code from public.vouchers', 'column "code" does not exist');
  perform t.expect_error('update public.discounts set value = 1', 'permission denied');
  if jsonb_array_length(public.list_vouchers(s)) <> 4 then raise exception 'list_vouchers wrong'; end if;
  if (select v->>'uses' from jsonb_array_elements(public.list_vouchers(s)) v where v->>'id' = t.v('d_v50')) <> '0' then raise exception 'uses not 0'; end if;
end $$;
reset role;
do $$ begin
  if exists (select 1 from public.audit_log where action = 'voucher_saved' and details::text ~ 'HV-') then raise exception 'code in audit log'; end if;
  if not exists (select 1 from public.audit_log where action = 'discount_saved') then raise exception 'discount_saved not logged'; end if;
end $$;

-- Another shop's owner sees and changes nothing here.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000c8'; select t.unlock_all();
do $$ begin
  if exists (select 1 from public.discounts where store_id = '80000000-0000-0000-0000-000000000008') then raise exception 'outsider sees discounts'; end if;
  if exists (select 1 from public.vouchers where store_id = '80000000-0000-0000-0000-000000000008') then raise exception 'outsider sees vouchers'; end if;
  perform t.expect_error(format('select public.voucher_code(%L, %L)', '80000000-0000-0000-0000-000000000008', t.v('d_v50')), 'not allowed');
  perform t.expect_error(format('select public.list_vouchers(%L)', '80000000-0000-0000-0000-000000000008'), 'not allowed');
end $$;
reset role;

-- Till: a cashier checks vouchers and asks a manager to approve a custom discount.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000b8';
do $$
declare s uuid := '80000000-0000-0000-0000-000000000008'; r record; j jsonb;
begin
  select * into r from public.start_staff_session_by_code(s, '181818');
  insert into t.vars values ('d_cash_tok', r.token);
  select * into r from public.start_staff_session_by_code(s, '282828');
  insert into t.vars values ('d_mgr_tok', r.token);
  -- The till's back office is closed: no discount setup from a cashier's session.
  perform t.expect_error(format('select public.save_discount(%L, null, %L, %L, 10, %L, true)', s, 'Sneaky', 'percent', 'order'), 'not allowed');
  perform t.expect_error(format('select public.voucher_code(%L, %L)', s, t.v('d_v50')), 'not allowed');
  if exists (select 1 from public.vouchers v where v.code_last4 is null) then raise exception 'last4 missing'; end if;

  j := public.check_voucher(t.v('d_cash_tok'), lower(replace(t.v('d_v50_code'), '-', ' ')));
  if not (j->>'ok')::boolean or j->>'voucher_id' <> t.v('d_v50') or j->>'kind' <> 'amount' or (j->>'value')::int <> 5000 then
    raise exception 'voucher check failed %', j; end if;
  j := public.check_voucher(t.v('d_cash_tok'), t.v('d_vold_code'));
  if j->>'reason' <> 'expired' then raise exception 'expired voucher: %', j; end if;
  j := public.check_voucher(t.v('d_cash_tok'), t.v('d_voff_code'));
  if j->>'reason' <> 'off' then raise exception 'off voucher: %', j; end if;
  j := public.check_voucher(t.v('d_cash_tok'), 'HV-2222-2222');
  if j->>'reason' <> 'unknown' or j ? 'voucher_id' then raise exception 'unknown voucher: %', j; end if;

  j := public.approve_discount(t.v('d_cash_tok'), t.v('d_cash')::uuid, '181818');
  if j->>'reason' <> 'not_manager' then raise exception 'cashier approved: %', j; end if;
  j := public.approve_discount(t.v('d_cash_tok'), t.v('d_mgr')::uuid, '000000');
  if j->>'reason' <> 'invalid' or j ? 'approval_id' then raise exception 'wrong code approved: %', j; end if;
  j := public.approve_discount(t.v('d_cash_tok'), t.v('d_mgr')::uuid, '282828');
  if not (j->>'ok')::boolean or j->>'approval_id' is null then raise exception 'manager approval failed: %', j; end if;
  insert into t.vars values ('d_appr1', j->>'approval_id');
end $$;
reset role;
do $$ begin
  if (select count(*) from public.audit_log where action = 'voucher_checked') <> 4 then raise exception 'voucher checks not logged'; end if;
  if not exists (select 1 from public.audit_log where action = 'discount_approved') then raise exception 'approval not logged'; end if;
end $$;
-- Anonymous visitors can call none of it.
set role anon;
select t.expect_error(format('select public.check_voucher(%L, %L)', 'x', 'HV-2222-2222'), 'permission denied');
select t.expect_error(format('select public.approve_discount(%L, null, %L)', 'x', '1'), 'permission denied');
reset role;
