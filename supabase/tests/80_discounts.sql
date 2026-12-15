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

  j := public.approve_discount(t.v('d_cash_tok'), t.v('d_cash')::uuid, '181818', 'amount', 1000, 'item');
  if j->>'reason' <> 'not_manager' then raise exception 'cashier approved: %', j; end if;
  j := public.approve_discount(t.v('d_cash_tok'), t.v('d_mgr')::uuid, '000000', 'amount', 1000, 'item');
  if j->>'reason' <> 'invalid' or j ? 'approval_id' then raise exception 'wrong code approved: %', j; end if;
  j := public.approve_discount(t.v('d_cash_tok'), t.v('d_mgr')::uuid, '282828', 'amount', 1000, 'item');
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
select t.expect_error(format('select public.approve_discount(%L, null, %L, %L, 1, %L)', 'x', '1', 'amount', 'order'), 'permission denied');
reset role;

-- ===== Task 2: orders with discounts =====
create function t.lines_disc(p_sale uuid) returns int[] language sql stable as $$
  select array_agg(discount_ore order by line_no) from public.sale_lines where sale_id = p_sale and parent_line_no is null $$;
grant execute on function t.lines_disc(uuid) to authenticated;
create function t.approve(p_kind text, p_value int, p_scope text) returns text language sql as $$
  select public.approve_discount(t.v('d_cash_tok'), t.v('d_mgr')::uuid, '282828', p_kind, p_value, p_scope)->>'approval_id' $$;
grant execute on function t.approve(text, int, text) to authenticated;
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000b8';
do $$
declare tok text := t.v('d_cash_tok'); r jsonb; sid uuid; d jsonb; a text;
  burger2 jsonb := jsonb_build_object('item_id', t.v('d_burger'), 'qty', 2, 'extras', jsonb_build_array(t.v('d_cheese')));
  fries jsonb := jsonb_build_object('item_id', t.v('d_fries'), 'qty', 1);
  coke jsonb := jsonb_build_object('item_id', t.v('d_coke'), 'qty', 1);
  burger1 jsonb := jsonb_build_object('item_id', t.v('d_burger'), 'qty', 1);
begin
  -- 2 burgers with cheese (140 kr) + fries (30 kr): 10 kr off the cold fries (approved), then Student 10 % off the rest.
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(burger2, fries), jsonb_build_array(
    jsonb_build_object('source', 'preset', 'discount_id', t.v('d_student')),
    jsonb_build_object('source', 'custom', 'kind', 'amount', 'value', 1000, 'reason', 'Cold fries', 'line', 2, 'approval_id', t.v('d_appr1'))));
  sid := (r->>'sale_id')::uuid;
  if (r->>'total_ore')::int <> 14400 or (r->>'vat_ore')::int <> 2880 or (r->>'discount_ore')::int <> 2600 then raise exception 'totals wrong: %', r; end if;
  if t.lines_disc(sid) <> array[1400, 1200] then raise exception 'line shares wrong: %', t.lines_disc(sid); end if;
  if (select array_agg(amount_ore order by n) from public.sale_discounts where sale_id = sid) <> array[1600, 1000] then raise exception 'discount rows wrong'; end if;
  if (select line_no from public.sale_discounts where sale_id = sid and n = 2) <> 3 then raise exception 'item discount must point at the fries line'; end if;
  if (select name || '/' || approved_by from public.sale_discounts where sale_id = sid and n = 2) <> 'Cold fries/' || t.v('d_mgr') then raise exception 'custom row wrong'; end if;
  if (select total_ore from public.sales where id = sid) <> 14400 then raise exception 'sale total not discounted'; end if;
  insert into t.vars values ('d_sale1', sid);

  -- The approval was for that one order only.
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(fries),
    jsonb_build_array(jsonb_build_object('source','custom','kind','amount','value',100,'reason','Again','approval_id',t.v('d_appr1')))),
    'a manager must approve a custom discount');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(fries),
    jsonb_build_array(jsonb_build_object('source','custom','kind','amount','value',100,'reason','No approval'))),
    'a manager must approve a custom discount');
  -- Someone else's approval (another person's session) does not count.
  a := t.approve('amount', 100, 'order');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', t.v('d_mgr_tok'), 'eat_in', jsonb_build_array(fries),
    jsonb_build_array(jsonb_build_object('source','custom','kind','amount','value',100,'reason','Not mine','approval_id',a))),
    'a manager must approve a custom discount');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(fries),
    jsonb_build_array(jsonb_build_object('source','custom','kind','amount','value',100,'reason','ok','approval_id',a))),
    'write why you give this discount');

  -- An item discount bigger than the item stops at the item; then there is nothing left for an order discount.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(fries), jsonb_build_array(
    jsonb_build_object('source','custom','kind','amount','value',5000,'reason','Free fries','line',1,'approval_id',t.approve('amount', 5000, 'item'))));
  if (r->>'total_ore')::int <> 0 or (r->>'vat_ore')::int <> 0 or t.lines_disc((r->>'sale_id')::uuid) <> array[3000] then raise exception 'cap wrong: %', r; end if;
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(fries),
    jsonb_build_array(jsonb_build_object('source','preset','discount_id',t.v('d_cold'),'line',1),
                      jsonb_build_object('source','custom','kind','percent','value',100,'reason','Free fries','line',1,'approval_id',t.approve('percent', 100, 'item')),
                      jsonb_build_object('source','preset','discount_id',t.v('d_student')))),
    'nothing left to discount');

  -- Leftover øre go to the first lines: 3 cokes, 10 kr off the order.
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(coke, coke, coke), jsonb_build_array(
    jsonb_build_object('source','custom','kind','amount','value',1000,'reason','Regular guest','approval_id',t.approve('amount', 1000, 'order'))));
  if t.lines_disc((r->>'sale_id')::uuid) <> array[334, 333, 333] or (r->>'total_ore')::int <> 6500 then raise exception 'leftover øre wrong: %', r; end if;
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);

  -- Rules.
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(coke),
    (select jsonb_agg(jsonb_build_object('source','preset','discount_id',t.v('d_student'))) from generate_series(1,6))), 'at most 5 discounts on one order');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(coke),
    jsonb_build_array(jsonb_build_object('source','preset','discount_id',t.v('d_off')))), 'that discount is switched off');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(coke),
    jsonb_build_array(jsonb_build_object('source','preset','discount_id',t.v('d_cold')))), 'choose the item for this discount');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(coke),
    jsonb_build_array(jsonb_build_object('source','preset','discount_id',t.v('d_cold'),'line',2))), 'choose the item for this discount');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(coke),
    jsonb_build_array(jsonb_build_object('source','custom','kind','percent','value',0,'reason','Zero','approval_id',t.approve('percent', 10, 'order')))), 'a percent discount is 1 to 100');

  -- Vouchers: once per order; a one-use voucher is held by a waiting order and freed when it is cancelled.
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(burger1),
    jsonb_build_array(jsonb_build_object('source','voucher','code',t.v('d_v20_code')), jsonb_build_object('source','voucher','code',lower(t.v('d_v20_code'))))),
    'that voucher is already on this order');
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(burger1), jsonb_build_array(jsonb_build_object('source','voucher','code',t.v('d_v20_code'))));
  if (r->>'total_ore')::int <> 5200 then raise exception 'percent voucher wrong: %', r; end if;
  if (select ref_id::text || name from public.sale_discounts where sale_id = (r->>'sale_id')::uuid) <> t.v('d_v20') || 'Party 20%' then raise exception 'voucher row wrong'; end if;
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(burger1),
    jsonb_build_array(jsonb_build_object('source','voucher','code',t.v('d_vold_code')))), 'that voucher has expired');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(burger1),
    jsonb_build_array(jsonb_build_object('source','voucher','code',t.v('d_voff_code')))), 'that voucher is switched off');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(burger1),
    jsonb_build_array(jsonb_build_object('source','voucher','code','HV-2222-2222'))), 'that voucher code is not known');

  r := public.create_sale(tok, 'eat_in', jsonb_build_array(burger1, fries), jsonb_build_array(jsonb_build_object('source','voucher','code',t.v('d_v50_code'))));
  if (r->>'total_ore')::int <> 4500 then raise exception 'amount voucher wrong: %', r; end if;
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(burger1),
    jsonb_build_array(jsonb_build_object('source','voucher','code',t.v('d_v50_code')))), 'that voucher has been used up');
  if public.check_voucher(tok, t.v('d_v50_code'))->>'reason' <> 'used_up' then raise exception 'check must say used up'; end if;
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(burger1), jsonb_build_array(jsonb_build_object('source','voucher','code',t.v('d_v50_code'))));
  if (r->>'total_ore')::int <> 1500 then raise exception 'voucher after cancel wrong: %', r; end if;
  perform public.pay_cash(tok, (r->>'sale_id')::uuid, 1500);
  -- A sale without discounts is unchanged.
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(coke));
  if (r->>'total_ore')::int <> 2500 or (r->>'discount_ore')::int <> 0 then raise exception 'plain sale changed: %', r; end if;
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);
  perform public.pay_cash(tok, t.v('d_sale1')::uuid, 14400);
end $$;
reset role;
do $$
declare bad int; h text;
begin
  if private.voucher_uses(t.v('d_v50')::uuid) <> 1 then raise exception 'paid voucher use not counted'; end if;
  if exists (select 1 from private.discount_approvals where used_sale is null and id = t.v('d_appr1')::uuid) then raise exception 'approval not marked used'; end if;
  -- Every finished sale (old ones too) still matches its hash.
  select count(*) into bad from public.sales s where s.hash is not null and s.hash <> private.sale_hash(s.id, s.status, s.finished_at, s.chain_seq, s.prev_hash);
  if bad > 0 then raise exception '% sales no longer match their hash', bad; end if;
  -- The hash covers the discounts: changing one changes it.
  begin
    alter table public.sale_discounts disable trigger sale_discounts_frozen;
    update public.sale_discounts set amount_ore = amount_ore - 1 where sale_id = t.v('d_sale1')::uuid and n = 1;
    select private.sale_hash(s.id, s.status, s.finished_at, s.chain_seq, s.prev_hash) into h from public.sales s where s.id = t.v('d_sale1')::uuid;
    if h = (select hash from public.sales where id = t.v('d_sale1')::uuid) then raise exception 'hash ignores discounts'; end if;
    raise exception 'undo';
  exception when others then if sqlerrm <> 'undo' then raise; end if;
  end;
  begin
    alter table public.sale_lines disable trigger sale_lines_frozen;
    update public.sale_lines set discount_ore = discount_ore - 1 where sale_id = t.v('d_sale1')::uuid and line_no = 1;
    select private.sale_hash(s.id, s.status, s.finished_at, s.chain_seq, s.prev_hash) into h from public.sales s where s.id = t.v('d_sale1')::uuid;
    if h = (select hash from public.sales where id = t.v('d_sale1')::uuid) then raise exception 'hash ignores line discounts'; end if;
    raise exception 'undo';
  exception when others then if sqlerrm <> 'undo' then raise; end if;
  end;
end $$;

-- ===== Task 3: refunds give back what was paid; the report shows discounts =====
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000b8';
do $$
declare tok text := t.v('d_cash_tok'); r jsonb; sid uuid; rid uuid; rep jsonb; x jsonb;
begin
  -- 3 burgers (195 kr) with Student 10 % = 19,50 kr off; paid 175,50 kr.
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', t.v('d_burger'), 'qty', 3)),
    jsonb_build_array(jsonb_build_object('source', 'preset', 'discount_id', t.v('d_student'))));
  sid := (r->>'sale_id')::uuid;
  if (r->>'total_ore')::int <> 17550 then raise exception 'sale wrong %', r; end if;
  perform public.pay_cash(tok, sid, 17550);
  -- Refund 1 burger: 65 kr less its third of the discount (6,50 kr).
  r := public.create_refund(tok, sid, '[{"line_no":1,"qty":1}]', 'Dropped it', 'cash', t.v('d_mgr')::uuid, '282828');
  rid := (r->>'refund_id')::uuid;
  if (r->>'total_ore')::int <> 5850 then raise exception 'first refund wrong %', r; end if;
  if (select discount_ore from public.sale_lines where sale_id = rid and line_no = 1) <> 650 then raise exception 'refund line discount wrong'; end if;
  if (select vat_ore from public.sales where id = rid) <> 1170 then raise exception 'refund moms wrong'; end if;
  if (select (lines->0->>'discount_ore')::int from public.refunds where sale_id = rid) <> 650 then raise exception 'refunds.lines lacks discount'; end if;
  -- Refund the other 2: the rest of the discount, so the two refunds add up to exactly what was paid.
  r := public.create_refund(tok, sid, '[{"line_no":1,"qty":2}]', 'Cold', 'cash', t.v('d_mgr')::uuid, '282828');
  if (r->>'total_ore')::int <> 11700 then raise exception 'second refund wrong %', r; end if;
  -- A refund of part of the cold-fries order: the fries line carries 12 kr of discounts, so 18 kr goes back.
  r := public.create_refund(tok, t.v('d_sale1')::uuid, '[{"line_no":3,"qty":1}]', 'Still cold', 'cash', t.v('d_mgr')::uuid, '282828');
  if (r->>'total_ore')::int <> 1800 then raise exception 'fries refund wrong %', r; end if;

  rep := public.x_report(tok)->'report';
  x := rep->'discounts';
  if (x->>'count')::int <> 4 or (x->>'amount_ore')::int <> 9550 or (x->>'refunded_ore')::int <> 3150 then raise exception 'report discounts wrong: %', x; end if;
  if (select (v->>'amount_ore')::int * 10 + (v->>'count')::int from jsonb_array_elements(x->'by_name') v where v->>'name' = 'Student') <> 35502
    then raise exception 'by name Student wrong: %', x->'by_name'; end if;
  if (select (v->>'amount_ore')::int from jsonb_array_elements(x->'by_name') v where v->>'name' = 'Custom' and v->>'source' = 'custom') <> 1000
    then raise exception 'by name Custom wrong: %', x->'by_name'; end if;
  if (select (v->>'amount_ore')::int from jsonb_array_elements(x->'by_name') v where v->>'source' = 'voucher') <> 5000
    then raise exception 'by name voucher wrong: %', x->'by_name'; end if;
  if (select (v->>'amount_ore')::int * 10 + (v->>'count')::int from jsonb_array_elements(x->'by_staff') v where v->>'name' = 'Cash8') <> 95504
    then raise exception 'by staff wrong: %', x->'by_staff'; end if;
end $$;
reset role;
-- Refunds of sales without discounts are unchanged (50_refunds covers them); this one has no discount at all.
do $$ begin
  if exists (select 1 from public.sale_lines l join public.sales s on s.id = l.sale_id where s.kind = 'refund' and l.parent_line_no is not null and l.discount_ore <> 0)
    then raise exception 'only top-level lines carry discounts'; end if;
end $$;
-- Uneven split: 3 cokes on one line (75 kr), 10 kr off; refunded one at a time they give back 21,67 + 21,66 + 21,67 = 65 kr.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000b8';
do $$
declare tok text := t.v('d_cash_tok'); r jsonb; sid uuid; got int[] := '{}';
begin
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', t.v('d_coke'), 'qty', 3)),
    jsonb_build_array(jsonb_build_object('source','custom','kind','amount','value',1000,'reason','Regular guest','approval_id',t.approve('amount', 1000, 'order'))));
  sid := (r->>'sale_id')::uuid;
  perform public.pay_cash(tok, sid, 6500);
  for i in 1..3 loop
    r := public.create_refund(tok, sid, '[{"line_no":1,"qty":1}]', 'Flat', 'cash', t.v('d_mgr')::uuid, '282828');
    got := got || (r->>'total_ore')::int;
  end loop;
  if got <> array[2167, 2166, 2167] then raise exception 'uneven refunds wrong: %', got; end if;
end $$;
reset role;
-- Cancelling the payment and trying again keeps the manager's approval (its order was cancelled, so nothing was given).
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000b8';
do $$
declare tok text := t.v('d_cash_tok'); a text := t.approve('amount', 500, 'order'); r jsonb; d jsonb;
begin
  d := jsonb_build_array(jsonb_build_object('source','custom','kind','amount','value',500,'reason','Long wait','approval_id',a));
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', t.v('d_coke'))), d);
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in',
    jsonb_build_array(jsonb_build_object('item_id', t.v('d_coke'))), d), 'a manager must approve a custom discount');
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', t.v('d_coke'))), d);
  if (r->>'total_ore')::int <> 2000 then raise exception 'retry after cancel wrong %', r; end if;
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);
end $$;
reset role;

-- ===== Review fixes =====
-- I1: the same ready-made discount can't be stacked on the same target.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000b8';
do $$
declare tok text := t.v('d_cash_tok'); r jsonb;
  coke jsonb := jsonb_build_object('item_id', t.v('d_coke'), 'qty', 1);
begin
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(coke),
    jsonb_build_array(jsonb_build_object('source','preset','discount_id',t.v('d_student')), jsonb_build_object('source','preset','discount_id',t.v('d_student')))),
    'that discount is already on this order');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(coke),
    jsonb_build_array(jsonb_build_object('source','preset','discount_id',t.v('d_cold'),'line',1), jsonb_build_object('source','preset','discount_id',t.v('d_cold'),'line',1))),
    'that discount is already on this order');
  -- The same item discount on two different items is fine.
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(coke, coke), jsonb_build_array(
    jsonb_build_object('source','preset','discount_id',t.v('d_cold'),'line',1), jsonb_build_object('source','preset','discount_id',t.v('d_cold'),'line',2)));
  if (r->>'total_ore')::int <> 3000 then raise exception 'two items, one discount each: %', r; end if;
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);
end $$;
-- I2: an approval is for the discount the manager saw: same kind, value and whole-order-or-item.
do $$
declare tok text := t.v('d_cash_tok'); a text; j jsonb;
  coke jsonb := jsonb_build_object('item_id', t.v('d_coke'), 'qty', 1);
begin
  perform t.expect_error(format('select public.approve_discount(%L, %L, %L, %L, 0, %L)', tok, t.v('d_mgr'), '282828', 'percent', 'order'), 'a percent discount is 1 to 100');
  perform t.expect_error(format('select public.approve_discount(%L, %L, %L, %L, 10, %L)', tok, t.v('d_mgr'), '282828', 'percent', 'shop'), 'whole order or one item');
  j := public.approve_discount(tok, t.v('d_mgr')::uuid, '282828', 'amount', 1000, 'order');
  a := j->>'approval_id';
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(coke),
    jsonb_build_array(jsonb_build_object('source','custom','kind','percent','value',100,'reason','Changed it','approval_id',a))), 'a manager must approve a custom discount');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(coke),
    jsonb_build_array(jsonb_build_object('source','custom','kind','amount','value',2000,'reason','Changed it','approval_id',a))), 'a manager must approve a custom discount');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'eat_in', jsonb_build_array(coke),
    jsonb_build_array(jsonb_build_object('source','custom','kind','amount','value',1000,'reason','Moved it','line',1,'approval_id',a))), 'a manager must approve a custom discount');
  j := public.create_sale(tok, 'eat_in', jsonb_build_array(coke),
    jsonb_build_array(jsonb_build_object('source','custom','kind','amount','value',1000,'reason','As approved','approval_id',a)));
  if (j->>'total_ore')::int <> 1500 then raise exception 'approved discount wrong %', j; end if;
  perform public.cancel_sale(tok, (j->>'sale_id')::uuid);
end $$;
reset role;
do $$ begin
  if not exists (select 1 from public.audit_log where action = 'discount_approved' and details->>'kind' = 'amount' and details->>'value' = '1000' and details->>'scope' = 'order')
    then raise exception 'approval details not logged'; end if;
end $$;
