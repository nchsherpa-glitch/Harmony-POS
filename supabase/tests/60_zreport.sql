-- Step 7 tests: X and Z reports, cash count, owner settings. A fresh shop so every total is known exactly.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-0000000000e6','owner6@x'), ('00000000-0000-0000-0000-0000000000f6','till6@x'),
  ('00000000-0000-0000-0000-0000000000d6','manager6@x');
insert into public.stores (id, name) values ('60000000-0000-0000-0000-000000000006','Z Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('60000000-0000-0000-0000-000000000006', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('60000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-0000000000e6','owner', now()),
  ('60000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-0000000000f6','till', now()),
  ('60000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-0000000000d6','manager', now());
create function t.store_seqs_once() returns int language sql security definer as $$
  select count(*)::int from t.sales s where s.store_id = '60000000-0000-0000-0000-000000000006' and s.chain_seq is not null
    and (select count(*) from public.z_reports z where z.store_id = s.store_id and s.chain_seq between z.from_seq and z.to_seq) <> 1 $$;
grant execute on function t.store_seqs_once() to authenticated;

-- Owner: staff and menu.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e6'; select t.unlock_all();
do $$
declare s uuid := '60000000-0000-0000-0000-000000000006'; cb uuid; g uuid; burger uuid; fries uuid; coke uuid; meal uuid;
begin
  insert into t.vars values ('z_ann', public.upsert_staff(s, null, 'Ann', t.role(s, 'cashier'), '111100', true));
  perform t.unlock_all();
  insert into t.vars values ('z_bo', public.upsert_staff(s, null, 'Bo', t.role(s, 'manager'), '222200', true));
  perform t.unlock_all();
  cb := public.save_category(s, null, 'Food', 1, true);
  g := public.save_modifier_group(s, null, 'Extras', null, '[{"name":"Cheese","price_ore":500}]');
  burger := public.save_item(s, null, cb, 'Burger', 'item', 6500, true, 1, array[g], null);
  fries := public.save_item(s, null, cb, 'Fries', 'item', 3000, true, 2, null, null);
  coke := public.save_item(s, null, cb, 'Coke', 'item', 2500, true, 3, null, null);
  meal := public.save_item(s, null, cb, 'Meal', 'meal', 9900, true, 4, null, jsonb_build_array(
    jsonb_build_object('name','Burger','options', jsonb_build_array(jsonb_build_object('item_id', burger))),
    jsonb_build_object('name','Side','options', jsonb_build_array(jsonb_build_object('item_id', fries))),
    jsonb_build_object('name','Drink','options', jsonb_build_array(jsonb_build_object('item_id', coke)))));
  insert into t.vars values ('z_burger', burger), ('z_fries', fries), ('z_coke', coke), ('z_meal', meal);
  insert into t.vars select 'z_cheese', id from public.modifiers where group_id = g;
  insert into t.vars select 'z_slot_' || lower(name), id from public.meal_slots where meal_item_id = meal;
end $$;
reset role;

-- Till: a known day of trade.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f6'; select t.unlock_all();
do $$
declare
  ann uuid := (select v from t.vars where k='z_ann'); bo uuid := (select v from t.vars where k='z_bo');
  burger text := (select v from t.vars where k='z_burger'); fries text := (select v from t.vars where k='z_fries');
  coke text := (select v from t.vars where k='z_coke'); meal text := (select v from t.vars where k='z_meal');
  cheese text := (select v from t.vars where k='z_cheese');
  ta text; tb text; r jsonb; s1 uuid; s3 uuid;
begin
  ta := (select token from public.start_staff_session_by_code((select store_id from public.staff where id = ann), '111100'));
  tb := (select token from public.start_staff_session_by_code((select store_id from public.staff where id = bo), '222200'));
  insert into t.vars values ('z_ta', ta), ('z_tb', tb);
  -- 1: eat in, 2 × burger with cheese + fries = 170 kr cash
  r := public.create_sale(ta, 'eat_in', jsonb_build_array(
    jsonb_build_object('item_id', burger, 'qty', 2, 'extras', jsonb_build_array(cheese)), jsonb_build_object('item_id', fries)));
  s1 := (r->>'sale_id')::uuid; perform public.pay_cash(ta, s1, 17000);
  insert into t.vars values ('z_s1', s1);
  -- 2: takeaway meal 99 kr, paid by card (below, as the card reader would)
  r := public.create_sale(ta, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', meal, 'choices', jsonb_build_array(
    jsonb_build_object('slot_id', (select v from t.vars where k='z_slot_burger'), 'item_id', burger),
    jsonb_build_object('slot_id', (select v from t.vars where k='z_slot_side'), 'item_id', fries),
    jsonb_build_object('slot_id', (select v from t.vars where k='z_slot_drink'), 'item_id', coke)))));
  insert into t.vars values ('z_s2', r->>'sale_id');
end $$;
reset role;
-- Card payment for order 2, recorded the way card_check does it.
insert into public.payments (sale_id, store_id, method, amount_ore, external_ref)
select id, store_id, 'card', total_ore, 'TXZ2' from t.sales where id = (select v from t.vars where k='z_s2')::uuid;
select private.finish_sale((select v from t.vars where k='z_s2')::uuid, 'paid');

set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f6'; select t.unlock_all();
do $$
declare
  ta text := (select v from t.vars where k='z_ta'); tb text := (select v from t.vars where k='z_tb');
  ann uuid := (select v from t.vars where k='z_ann'); bo uuid := (select v from t.vars where k='z_bo');
  fries text := (select v from t.vars where k='z_fries'); s1 uuid := (select v from t.vars where k='z_s1');
  r jsonb; s3 uuid; x jsonb; rep jsonb; z jsonb; zr record; it jsonb;
begin
  -- 3: an order left open blocks closing; then it is cancelled.
  r := public.create_sale(ta, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', fries)));
  s3 := (r->>'sale_id')::uuid;
  x := public.x_report(ta);
  if jsonb_array_length(x->'pending') <> 1 or (x->'pending'->0->>'order_no')::int <> 3 then raise exception 'X must list the open order: %', x->'pending'; end if;
  perform t.expect_error(format('select public.close_day(%L, 0, 0, null, %L, %L, 0)', ta, bo, '222200'), 'open orders');
  perform public.cancel_sale(ta, s3);
  -- 4: Bo sells fries 30 kr cash, takeaway
  r := public.create_sale(tb, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', fries)));
  perform public.pay_cash(tb, (r->>'sale_id')::uuid, 3000);
  -- 5: refund of one burger with cheese from order 1 (70 kr cash), approved by Bo
  r := public.create_refund(ta, s1, '[{"line_no":1,"qty":1}]', 'Dropped it', 'cash', bo, '222200');
  if not (r->>'ok')::boolean then raise exception 'refund failed: %', r; end if;

  -- X report figures
  x := public.x_report(ta); rep := x->'report';
  if jsonb_array_length(x->'pending') <> 0 or x->>'opening_ore' is not null or x->>'last_z_no' is not null then raise exception 'X before Z1: %', x; end if;
  if rep->'sales' <> '{"count":3,"total_ore":29900,"vat_ore":5980}' then raise exception 'sales: %', rep->'sales'; end if;
  if rep->'refunds' <> '{"count":1,"total_ore":7000,"vat_ore":1400}' then raise exception 'refunds: %', rep->'refunds'; end if;
  if (rep->>'net_ore')::int <> 22900 then raise exception 'net: %', rep->'net_ore'; end if;
  if rep->'methods' <> '{"cash_in_ore":20000,"cash_out_ore":7000,"card_in_ore":9900,"card_out_ore":0,"giftcard_in_ore":0,"giftcard_out_ore":0,"online_in_ore":0,"online_out_ore":0}' then raise exception 'methods: %', rep->'methods'; end if;
  if rep->'dine' <> '{"eat_in_ore":10000,"takeaway_ore":12900}' then raise exception 'dine: %', rep->'dine'; end if;
  if rep->'vat'->0->>'net_vat_ore' <> '4580' or rep->'vat'->0->>'net_ex_vat_ore' <> '18320' then raise exception 'vat: %', rep->'vat'; end if;
  if rep->'cancelled' <> '{"count":1,"total_ore":3000}' then raise exception 'cancelled: %', rep->'cancelled'; end if;
  if (select jsonb_agg(jsonb_build_object('n', e->>'name', 'sc', e->'sales_count', 'so', e->'sales_ore', 'rc', e->'refunds_count', 'ro', e->'refunds_ore'))
      from jsonb_array_elements(rep->'staff') e)
     <> '[{"n":"Ann","sc":2,"so":26900,"rc":1,"ro":7000},{"n":"Bo","sc":1,"so":3000,"rc":0,"ro":0}]' then
    raise exception 'staff: %', rep->'staff';
  end if;
  -- Items: net of the refund, and the items inside the meal counted too.
  select e into it from jsonb_array_elements(rep->'items') e where e->>'name' = 'Burger' and e->>'line_type' = 'item';
  if (it->>'qty')::int <> 1 or (it->>'amount_ore')::int <> 6500 then raise exception 'burger: %', it; end if;
  select e into it from jsonb_array_elements(rep->'items') e where e->>'name' = 'Cheese';
  if (it->>'qty')::int <> 1 or (it->>'amount_ore')::int <> 500 then raise exception 'cheese: %', it; end if;
  select e into it from jsonb_array_elements(rep->'items') e where e->>'name' = 'Fries' and e->>'line_type' = 'item';
  if (it->>'qty')::int <> 2 then raise exception 'fries: %', it; end if;
  select e into it from jsonb_array_elements(rep->'items') e where e->>'name' = 'Coke' and e->>'line_type' = 'choice';
  if (it->>'qty')::int <> 1 then raise exception 'coke in the meal must count: %', rep->'items'; end if;
  if rep->'first'->>'order_no' <> '1' or rep->'last'->>'order_no' <> '5' then raise exception 'first/last: % %', rep->'first', rep->'last'; end if;
  insert into t.vars values ('z_x1', rep::text);

  -- Close day 1: starting cash 1000 kr; expected 1000 + 200 − 70 = 1130 kr; counted 1120 (10 short).
  perform t.expect_error(format('select public.close_day(%L, 112000, 12000, %L, %L, %L, null)', ta, 'Wrong change', bo, '222200'), 'starting cash');
  perform t.expect_error(format('select public.close_day(%L, 112000, 12000, null, %L, %L, 100000)', ta, bo, '222200'), 'why the cash is short');
  perform t.expect_error(format('select public.close_day(%L, 112000, 12000, %L, %L, %L, 100000)', ta, '  ', bo, '222200'), 'why the cash is short');
  perform t.expect_error(format('select public.close_day(%L, 112000, 112001, %L, %L, %L, 100000)', ta, 'Wrong change', bo, '222200'), 'more to the bank');
  perform t.expect_error(format('select public.close_day(%L, -1, 0, %L, %L, %L, 100000)', ta, 'Wrong change', bo, '222200'), 'between 0 and');
  z := public.close_day(ta, 112000, 12000, 'Wrong change', ann, '111100', 100000);
  if z->>'reason' <> 'not_manager' then raise exception 'a cashier cannot approve: %', z; end if;
  z := public.close_day(ta, 112000, 12000, 'Wrong change', bo, '000000', 100000);
  if z->>'reason' <> 'invalid' then raise exception 'wrong PIN: %', z; end if;
  if t.failed(bo) <> 1 then raise exception 'a wrong PIN must count'; end if;
  if exists (select 1 from t.z_reports where store_id = '60000000-0000-0000-0000-000000000006') then raise exception 'no Z without approval'; end if;
  z := public.close_day(ta, 112000, 12000, 'Wrong change', bo, '222200', 100000);
  if not (z->>'ok')::boolean or (z->>'z_no')::int <> 1 then raise exception 'Z1: %', z; end if;
  select * into zr from t.z_reports where id = (z->>'z_id')::uuid;
  if zr.opening_ore <> 100000 or zr.expected_ore <> 113000 or zr.counted_ore <> 112000 or zr.difference_ore <> -1000
     or zr.to_bank_ore <> 12000 or zr.next_opening_ore <> 100000 or zr.reason <> 'Wrong change'
     or zr.grand_sales_ore <> 29900 or zr.grand_refunds_ore <> 7000 or zr.closed_by <> ann or zr.approved_by <> bo
     or zr.from_seq <> 1 or zr.prev_hash is not null then
    raise exception 'Z1 row wrong: %', row_to_json(zr);
  end if;
  if zr.report <> (select v from t.vars where k='z_x1')::jsonb then raise exception 'Z1 must hold exactly the X figures'; end if;
  insert into t.vars values ('z_z1', zr.id);

  -- After the Z: an empty period starting from tomorrow's opening cash.
  x := public.x_report(ta);
  if (x->>'opening_ore')::int <> 100000 or (x->>'expected_ore')::int <> 100000 or (x->>'last_z_no')::int <> 1
     or (x->'report'->'sales'->>'count')::int <> 0 then raise exception 'X after Z1: %', x; end if;

  -- Period 2: refund of fries from order 1 (an order on Z1) lands here; a new burger sale 65 kr cash.
  r := public.create_refund(ta, s1, '[{"line_no":3,"qty":1}]', 'Cold fries', 'cash', bo, '222200');
  if not (r->>'ok')::boolean then raise exception 'second refund: %', r; end if;
  r := public.create_sale(ta, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', (select v from t.vars where k='z_burger'))));
  perform public.pay_cash(ta, (r->>'sale_id')::uuid, 6500);
  -- expected 1000 + 65 − 30 = 1035 kr; counted exactly → no reason needed
  z := public.close_day(ta, 103500, 3500, null, bo, '222200', null);
  if not (z->>'ok')::boolean or (z->>'z_no')::int <> 2 then raise exception 'Z2: %', z; end if;
  select * into zr from t.z_reports where id = (z->>'z_id')::uuid;
  if zr.difference_ore <> 0 or zr.reason is not null or zr.opening_ore <> 100000 or zr.next_opening_ore <> 100000
     or (zr.report->'refunds'->>'total_ore')::int <> 3000 or (zr.report->'sales'->>'total_ore')::int <> 6500
     or zr.grand_sales_ore <> 36400 or zr.grand_refunds_ore <> 10000
     or zr.prev_hash <> (select hash from t.z_reports where id = (select v from t.vars where k='z_z1')::uuid) then
    raise exception 'Z2 row wrong: %', row_to_json(zr);
  end if;

  -- Z3: nothing sold; over needs a reason too.
  perform t.expect_error(format('select public.close_day(%L, 100500, 0, null, %L, %L, null)', ta, bo, '222200'), 'why the cash is over');
  z := public.close_day(ta, 100000, 0, null, bo, '222200', null);
  select * into zr from t.z_reports where id = (z->>'z_id')::uuid;
  if zr.z_no <> 3 or zr.to_seq <> zr.from_seq - 1 or (zr.report->'sales'->>'count')::int <> 0 then raise exception 'empty Z3: %', row_to_json(zr); end if;

  if t.store_seqs_once() <> 0 then raise exception 'every finished sale must be on exactly one Z'; end if;

  -- Nobody can write Z reports or settings directly.
  perform t.expect_error('insert into public.z_reports (store_id, z_no, from_seq, to_seq, period_start, period_end, closed_by, approved_by,
    opening_ore, expected_ore, counted_ore, difference_ore, to_bank_ore, next_opening_ore, grand_sales_ore, grand_refunds_ore, report, hash)
    values (''60000000-0000-0000-0000-000000000006'', 9, 1, 1, now(), now(), ''' || ann || ''', ''' || bo || ''', 0,0,0,0,0,0,0,0, ''{}'', ''x'')', 'permission denied');
  perform t.expect_error('update public.z_reports set counted_ore = 0', 'permission denied');
end $$;
reset role;

-- Owner settings.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e6'; select t.unlock_all();
do $$
declare s uuid := '60000000-0000-0000-0000-000000000006'; st record;
begin
  perform t.expect_error('update public.settings set tax_rate = 0', 'permission denied');
  perform t.expect_error('insert into public.settings (store_id) values (''60000000-0000-0000-0000-000000000006'')', 'permission denied');
  perform t.expect_error(format('select public.save_settings(%L, %L, null, %L, null, null, null, 25, %L)', s, 'Z Shop', '1234', '04:00'), '8 digits');
  perform t.expect_error(format('select public.save_settings(%L, %L, null, null, null, null, null, 25, %L)', s, ' ', '04:00'), 'shop name');
  perform t.expect_error(format('select public.save_settings(%L, %L, null, null, null, null, null, 25, %L)', s, 'Z Shop', '11:00'), 'between 00:00 and 08:00');
  -- Right after a Z: day end may change.
  perform public.save_settings(s, 'Z Burger', E'Nørregade 1\n1165 København K', '12 34 56 78', '+45 11 22 33 44', null, 'Tak for besøget!', 25, '03:00');
  select * into st from public.settings where store_id = s;
  if st.cvr <> '12345678' or st.address not like 'Nørregade 1%' or st.business_day_close <> '03:00' or st.receipt_footer <> 'Tak for besøget!'
     or (select name from public.stores where id = s) <> 'Z Burger' then raise exception 'settings not saved: %', row_to_json(st); end if;
  if (select details->'cvr'->>'to' from public.audit_log where store_id = s and action = 'settings_saved' order by id desc limit 1) <> '12345678' then
    raise exception 'settings change must be logged with from/to';
  end if;
  -- Saving the same again changes nothing and logs nothing.
  perform public.save_settings(s, 'Z Burger', E'Nørregade 1\n1165 København K', '12345678', '+45 11 22 33 44', null, 'Tak for besøget!', 25, '03:00');
  if (select count(*) from public.audit_log where store_id = s and action = 'settings_saved') <> 1 then raise exception 'no change, no log'; end if;
end $$;
reset role;
-- A sale opens the period: now the tax rate is locked, other fields are not.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f6'; select t.unlock_all();
do $$ declare r jsonb; ta text := (select v from t.vars where k='z_ta'); begin
  r := public.create_sale(ta, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', (select v from t.vars where k='z_fries'))));
  perform public.pay_cash(ta, (r->>'sale_id')::uuid, 3000);
  -- the till account is not the owner
  perform t.expect_error(format('select public.save_settings(%L, %L, null, null, null, null, null, 25, %L)', '60000000-0000-0000-0000-000000000006', 'X', '04:00'), 'not allowed');  -- not even past the back-office check
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000d6'; select t.unlock_all();  -- manager account
select t.expect_error(format('select public.save_settings(%L, %L, null, null, null, null, null, 25, %L)', '60000000-0000-0000-0000-000000000006', 'X', '03:00'), 'only the owner');
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e6'; select t.unlock_all();
do $$ declare s uuid := '60000000-0000-0000-0000-000000000006'; begin
  perform t.expect_error(format('select public.save_settings(%L, %L, null, null, null, null, null, 12, %L)', s, 'Z Burger', '03:00'), 'right after closing the day');
  perform t.expect_error(format('select public.save_settings(%L, %L, null, null, null, null, null, 25, %L)', s, 'Z Burger', '04:00'), 'right after closing the day');
  perform public.save_settings(s, 'Z Burger', 'Nørregade 2', null, null, null, null, 25, '03:00');
  if (select address from public.settings where store_id = s) <> 'Nørregade 2' then raise exception 'address change must be allowed with sales open'; end if;
  -- Reprint is logged.
  perform public.z_reprinted((select v from t.vars where k='z_z1')::uuid);
  if not exists (select 1 from public.audit_log where store_id = s and action = 'z_reprint' and details->>'z_no' = '1') then raise exception 'reprint must be logged'; end if;
end $$;
reset role;

-- Other people.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e1'; select t.unlock_all();  -- owner of another shop
do $$ begin
  if exists (select 1 from public.z_reports where store_id = '60000000-0000-0000-0000-000000000006') then raise exception 'another shop must not see our Z reports'; end if;
  perform t.expect_error(format('select public.z_reprinted(%L)', (select v from t.vars where k='z_z1')), 'not found');
  perform t.expect_error(format('select public.save_settings(%L, %L, null, null, null, null, null, 25, %L)', '60000000-0000-0000-0000-000000000006', 'X', '03:00'), 'not allowed');
  perform t.expect_error(format('select public.x_report(%L)', (select v from t.vars where k='z_ta')), 'PIN sign-in has expired');
end $$;
reset role;
set role anon;
select t.expect_error('select public.x_report(''x'')', 'permission denied');
select t.expect_error('select public.close_day(''x'', 0, 0, null, null, null, 0)', 'permission denied');
select t.expect_error('select * from public.z_reports', 'permission denied');
reset role;

-- Permanence, chain and log (database owner).
do $$ declare bad int; begin
  perform t.expect_error('update public.z_reports set counted_ore = 0', 'never be changed');
  perform t.expect_error('delete from public.z_reports', 'never be changed');
  perform t.expect_error('truncate public.z_reports cascade', 'never be changed');
  select count(*) into bad from public.z_reports z where z.hash <> private.z_hash(z)
    or z.prev_hash is distinct from (select p.hash from public.z_reports p where p.store_id = z.store_id and p.z_no = z.z_no - 1);
  if bad <> 0 then raise exception 'Z chain broken'; end if;
  if (select count(*) from public.audit_log where store_id = '60000000-0000-0000-0000-000000000006' and action = 'z_report') <> 3 then
    raise exception 'each Z must be logged';
  end if;
  if not exists (select 1 from public.audit_log where store_id = '60000000-0000-0000-0000-000000000006' and action = 'x_report') then
    raise exception 'X views must be logged';
  end if;
end $$;
