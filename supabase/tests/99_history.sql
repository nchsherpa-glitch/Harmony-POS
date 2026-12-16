-- Order history with profit (managers), the till's order list (cashiers: today only), and food cost hidden from the till.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-000000000991','owner991@x'), ('00000000-0000-0000-0000-000000000992','till992@x');
insert into public.stores (id, name) values ('99000000-0000-0000-0000-000000000001','History Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('99000000-0000-0000-0000-000000000001', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('99000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000991','owner', now()),
  ('99000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000992','till', now());

-- Menu: a burger costing 1920 øre, a Coke with no recipe.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000991';
do $$
declare s uuid := '99000000-0000-0000-0000-000000000001'; c uuid; burger uuid; coke uuid; mince uuid; bun uuid; ched uuid; onion uuid;
begin
  insert into t.vars values ('h_cash', public.upsert_staff(s, null, 'Cash99', t.role(s, 'cashier'), '191919', true));
  insert into t.vars values ('h_mgr', public.upsert_staff(s, null, 'Mgr99', t.role(s, 'manager'), '292929', true));
  perform t.unlock(s, 'manager');
  c := public.save_category(s, null, 'Food', 1, true);
  burger := public.save_item(s, null, c, 'Buff Burger', 'item', 8500, true, 1, null, null);
  coke := public.save_item(s, null, c, 'Coke', 'item', 2500, true, 2, null, null);
  mince := public.save_ingredient(s, null, 'Buff mince', 'g', 1000, 12000, true);
  bun := public.save_ingredient(s, null, 'Bun', 'pcs', 48, 9600, true);
  ched := public.save_ingredient(s, null, 'Cheddar', 'pcs', 10, 2500, true);
  onion := public.save_ingredient(s, null, 'Onion', 'g', 1000, 1500, true);
  perform public.set_item_recipe(s, burger, jsonb_build_array(
    jsonb_build_object('ingredient_id', mince, 'qty', 120), jsonb_build_object('ingredient_id', bun, 'qty', 1),
    jsonb_build_object('ingredient_id', ched, 'qty', 1), jsonb_build_object('ingredient_id', onion, 'qty', 20)));
  insert into t.vars values ('h_burger', burger), ('h_coke', coke);
end $$;
reset role;

-- Orders on the till: A burger (cash, to become yesterday's), G a gift card, B burger + Coke paid 50 kr gift card + cash,
-- C Coke takeaway cash, X cancelled.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000992';
do $$
declare s uuid := '99000000-0000-0000-0000-000000000001'; tok text; mtok text; r jsonb; a uuid; g uuid; b uuid; c uuid; code text;
begin
  tok := (select token from public.start_staff_session_by_code(s, '191919'));
  mtok := (select token from public.start_staff_session_by_code(s, '292929'));
  insert into t.vars values ('h_tok', tok), ('h_mtok', mtok);
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', t.v('h_burger'))));
  a := (r->>'sale_id')::uuid; perform public.pay_cash(tok, a, 8500);
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(jsonb_build_object('giftcard', jsonb_build_object('value_ore', 5000))));
  g := (r->>'sale_id')::uuid; perform public.pay_cash(tok, g, 5000);
  code := public.gift_card_codes_for_sale(tok, g)->0->>'code';
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', t.v('h_burger')), jsonb_build_object('item_id', t.v('h_coke'))));
  b := (r->>'sale_id')::uuid; perform public.pay_giftcard(tok, b, code); perform public.pay_cash(tok, b, 6000);
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('h_coke'))));
  c := (r->>'sale_id')::uuid; perform public.pay_cash(tok, c, 2500);
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(jsonb_build_object('item_id', t.v('h_coke'))));
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);
  insert into t.vars values ('h_a', a), ('h_g', g), ('h_b', b), ('h_c', c);
  if (select status from public.sales where id = b) <> 'paid' then raise exception 'B not paid'; end if;
end $$;
reset role;
-- A happened yesterday (the business day is not part of the sale's seal).
alter table public.sales disable trigger sales_guard;
update public.sales set business_day = business_day - 1 where id = t.v('h_a')::uuid;
alter table public.sales enable trigger sales_guard;
-- Today's refund of yesterday's order A.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000992';
do $$
declare rf jsonb;
begin
  rf := public.create_refund(t.v('h_tok'), t.v('h_a')::uuid, '[{"line_no":1,"qty":1}]'::jsonb, 'Cold food', 'cash', t.v('h_mgr')::uuid, '292929');
  insert into t.vars values ('h_rf', rf->>'refund_id');
end $$;

-- The till: a cashier sees today only, a manager any day; the till account can't read food cost.
do $$
declare s uuid := '99000000-0000-0000-0000-000000000001'; d date := (select business_day from public.sales where id = t.v('h_b')::uuid); j jsonb;
begin
  insert into t.vars values ('h_day', d);
  j := public.till_orders(t.v('h_tok'), d);
  if jsonb_array_length(j) <> 5 then raise exception 'till today %', jsonb_array_length(j); end if;  -- G, B, C, X, refund
  if (select array_agg(x->>'id') from jsonb_array_elements(j) x where x->>'id' = t.v('h_b')) is null then raise exception 'B missing'; end if;
  if (select x->'methods' from jsonb_array_elements(j) x where x->>'id' = t.v('h_b')) <> '["cash", "giftcard"]'::jsonb
    then raise exception 'B methods %', (select x->'methods' from jsonb_array_elements(j) x where x->>'id' = t.v('h_b')); end if;
  if (j->0->>'order_no')::int < (j->1->>'order_no')::int then raise exception 'not newest first'; end if;
  perform t.expect_error(format('select public.till_orders(%L, %L)', t.v('h_tok'), d - 1), 'only a manager can look at earlier days');
  if jsonb_array_length(public.till_orders(t.v('h_mtok'), d - 1)) <> 1 then raise exception 'manager yesterday'; end if;
  perform t.expect_error(format('select public.till_orders(%L, %L)', 'nope', d), 'expired');
  perform t.expect_error('select cost_ore from public.sale_lines limit 1', 'permission denied');
  perform line_no, name, discount_ore from public.sale_lines limit 1;
  perform t.expect_error(format('select public.order_history(%L, %L, %L, %L, 0)', s, d, d, '{}'), 'not allowed');
  perform t.expect_error(format('select public.order_costs(%L, %L)', s, t.v('h_b')), 'not allowed');
end $$;
reset role;

-- The owner's history.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000991';
do $$
declare s uuid := '99000000-0000-0000-0000-000000000001'; d date := t.v('h_day')::date; h jsonb; rf jsonb; ids text[];
begin
  perform t.unlock(s, 'manager');
  h := public.order_history(s, d - 1, d, '{}', 0);
  -- A, G, B, C and the refund; never the cancelled one.
  if jsonb_array_length(h->'rows') <> 5 or (h #>> '{totals,orders}')::int <> 5 then raise exception 'rows %', h; end if;
  if (h->>'has_more')::boolean then raise exception 'has_more'; end if;
  -- Food: A 6800 ex, B 8800 ex (11000 incl.), C 2000 ex, refund −6800; G is a gift card, not food.
  if (h #>> '{totals,net_ex_vat_ore}')::int <> 6800 + 8800 + 2000 - 6800 then raise exception 'net %', h->'totals'; end if;
  if (h #>> '{totals,cost_ore}')::int <> 1920 + 1920 - 1920 then raise exception 'cost %', h->'totals'; end if;
  if (h #>> '{totals,profit_ore}')::int <> 10800 - 1920 then raise exception 'profit %', h->'totals'; end if;
  if (h #>> '{totals,missing_lines}')::int <> 2 then raise exception 'missing %', h->'totals'; end if;
  rf := (select x from jsonb_array_elements(h->'rows') x where x->>'kind' = 'refund');
  if (rf->>'original_order_no')::int <> (select order_no from public.sales where id = t.v('h_a')::uuid)
     or (rf->>'original_business_day')::date <> d - 1 or (rf->>'business_day')::date <> d
     or (rf->>'total_ore')::int <> -8500 or (rf->>'cost_ore')::int <> -1920 or (rf->>'profit_ore')::int <> -4880
     or rf->>'staff_name' <> 'Cash99' then raise exception 'refund row %', rf; end if;
  if (select x->>'summary' from jsonb_array_elements(h->'rows') x where x->>'id' = t.v('h_b')) <> 'Buff Burger, Coke'
    then raise exception 'summary'; end if;
  if (select (x->>'missing')::int from jsonb_array_elements(h->'rows') x where x->>'id' = t.v('h_b')) <> 1 then raise exception 'B missing'; end if;
  if (select (x->>'profit_ore')::int from jsonb_array_elements(h->'rows') x where x->>'id' = t.v('h_b')) <> 8800 - 1920 then raise exception 'B profit'; end if;
  -- Newest first.
  if (h #>> '{rows,0,kind}') <> 'refund' then raise exception 'order %', h #>> '{rows,0,kind}'; end if;

  -- Filters.
  if (select array_agg(x->>'id' order by x->>'id') from jsonb_array_elements(public.order_history(s, d - 1, d, '{"method":"giftcard"}', 0)->'rows') x)
     <> array[t.v('h_b')] then raise exception 'giftcard filter'; end if;
  if jsonb_array_length(public.order_history(s, d - 1, d, '{"method":"cash"}', 0)->'rows') <> 5 then raise exception 'cash filter'; end if;
  if jsonb_array_length(public.order_history(s, d - 1, d, '{"method":"card"}', 0)->'rows') <> 0 then raise exception 'card filter'; end if;
  if jsonb_array_length(public.order_history(s, d - 1, d, '{"kind":"refund"}', 0)->'rows') <> 1 then raise exception 'kind filter'; end if;
  if public.order_history(s, d - 1, d, '{"dine":"takeaway"}', 0) #>> '{rows,0,id}' <> t.v('h_c') then raise exception 'dine filter'; end if;
  if public.order_history(s, d - 1, d, jsonb_build_object('order_no', (select order_no from public.sales where id = t.v('h_c')::uuid)), 0)
     #>> '{totals,orders}' <> '1' then raise exception 'order no filter'; end if;
  if jsonb_array_length(public.order_history(s, d - 1, d, jsonb_build_object('staff_id', t.v('h_mgr')), 0)->'rows') <> 0 then raise exception 'staff filter'; end if;
  if jsonb_array_length(public.order_history(s, d, d, '{}', 0)->'rows') <> 4 then raise exception 'one day'; end if;

  -- Order detail costs.
  if public.order_costs(s, t.v('h_b')::uuid) <> '[{"line_no": 1, "cost_ore": 1920}, {"line_no": 2, "cost_ore": null}]'::jsonb
    then raise exception 'order_costs %', public.order_costs(s, t.v('h_b')::uuid); end if;
  perform t.expect_error(format('select public.order_costs(%L, %L)', s, gen_random_uuid()), 'order not found');

  -- Errors.
  perform t.expect_error(format('select public.order_history(%L, %L, %L, %L, 0)', s, d, d - 1, '{}'), 'the end date is before the start date');
  perform t.expect_error(format('select public.order_history(%L, %L, %L, %L, 0)', s, d - 366, d, '{}'), 'choose at most one year');
  perform t.expect_error(format('select public.order_history(%L, %L, %L, %L, 0)', s, d, d, '{"method":"cheque"}'), 'unknown payment method');
end $$;
reset role;

-- Paging: 51 more cash sales today.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000992';
do $$
declare r jsonb;
begin
  for i in 1..51 loop
    r := public.create_sale(t.v('h_tok'), 'eat_in', jsonb_build_array(jsonb_build_object('item_id', t.v('h_coke'))));
    perform public.pay_cash(t.v('h_tok'), (r->>'sale_id')::uuid, 2500);
  end loop;
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000991';
do $$
declare s uuid := '99000000-0000-0000-0000-000000000001'; d date := t.v('h_day')::date; p0 jsonb; p1 jsonb; everything jsonb;
begin
  p0 := public.order_history(s, d - 1, d, '{}', 0);
  p1 := public.order_history(s, d - 1, d, '{}', 1);
  if jsonb_array_length(p0->'rows') <> 50 or not (p0->>'has_more')::boolean then raise exception 'page 0'; end if;
  if jsonb_array_length(p1->'rows') <> 6 or (p1->>'has_more')::boolean then raise exception 'page 1 %', jsonb_array_length(p1->'rows'); end if;
  if (p0 #>> '{totals,orders}')::int <> 56 or (p1 #>> '{totals,orders}')::int <> 56 then raise exception 'totals on pages'; end if;
  if exists (select 1 from jsonb_array_elements(p0->'rows') a join jsonb_array_elements(p1->'rows') b on a->>'id' = b->>'id') then raise exception 'repeat'; end if;
  everything := public.order_history(s, d - 1, d, '{}', null);
  if jsonb_array_length(everything->'rows') <> 56 or (everything->>'has_more')::boolean then raise exception 'download'; end if;
end $$;
reset role;
