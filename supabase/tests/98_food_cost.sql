-- Food cost on every sale line (stored once), refunds take their share, and the admin-only Food cost report.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-000000000981','owner981@x'), ('00000000-0000-0000-0000-000000000982','till982@x');
insert into public.stores (id, name) values ('98000000-0000-0000-0000-000000000001','Cost Shop 2');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('98000000-0000-0000-0000-000000000001', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('98000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000981','owner', now()),
  ('98000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000982','till', now());

set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000981';
do $$
declare s uuid := '98000000-0000-0000-0000-000000000001'; c uuid; g uuid; burger uuid; mince uuid; bun uuid; ched uuid; onion uuid;
  tiny uuid; dust uuid; free uuid; meal uuid;
begin
  insert into t.vars values ('f_cash', public.upsert_staff(s, null, 'Cash98', t.role(s, 'cashier'), '181818', true));
  insert into t.vars values ('f_mgr', public.upsert_staff(s, null, 'Mgr98', t.role(s, 'manager'), '282828', true));
  perform t.unlock(s, 'manager');
  c := public.save_category(s, null, 'Burgers', 1, true);
  g := public.save_modifier_group(s, null, 'Extras', null, '[{"name":"Cheese","price_ore":0}]'::jsonb);
  burger := public.save_item(s, null, c, 'Buff Burger', 'item', 8500, true, 1, array[g], null);
  mince := public.save_ingredient(s, null, 'Buff mince', 'g', 1000, 12000, true);
  bun := public.save_ingredient(s, null, 'Bun', 'pcs', 48, 9600, true);
  ched := public.save_ingredient(s, null, 'Cheddar', 'pcs', 10, 2500, true);
  onion := public.save_ingredient(s, null, 'Onion', 'g', 1000, 1500, true);
  perform public.set_item_recipe(s, burger, jsonb_build_array(
    jsonb_build_object('ingredient_id', mince, 'qty', 120), jsonb_build_object('ingredient_id', bun, 'qty', 1),
    jsonb_build_object('ingredient_id', ched, 'qty', 1), jsonb_build_object('ingredient_id', onion, 'qty', 20)));
  perform public.set_modifier_recipe(s, (select id from public.modifiers where group_id = g), jsonb_build_array(jsonb_build_object('ingredient_id', ched, 'qty', 1)));
  -- 7 g of something at 999 øre per kg: 6,993 øre → 7.
  dust := public.save_ingredient(s, null, 'Dust', 'g', 1000, 999, true);
  tiny := public.save_item(s, null, c, 'Tiny', 'item', 100, true, 2, null, null);
  perform public.set_item_recipe(s, tiny, jsonb_build_array(jsonb_build_object('ingredient_id', dust, 'qty', 7)));
  -- A burger with a typed recipe and no ingredient lines.
  free := public.save_item(s, null, c, 'Free Burger', 'item', 5000, true, 3, null, null);
  perform public.set_item_ingredients(s, free, E'Patty\nOnion');
  meal := public.save_item(s, null, c, 'Meal', 'meal', 9900, true, 4, null,
    jsonb_build_array(jsonb_build_object('name','Burger','options',jsonb_build_array(jsonb_build_object('item_id',burger,'price_ore',0)))));
  insert into t.vars values ('f_burger', burger), ('f_cheese', (select id::text from public.modifiers where group_id = g)),
    ('f_tiny', tiny), ('f_free', free), ('f_meal', meal), ('f_slot', (select id::text from public.meal_slots where meal_item_id = meal)),
    ('f_mince', mince);
end $$;
reset role;

create function t.costs(p_sale uuid) returns text[] language sql security definer as $$
  select array_agg(line_type || ':' || coalesce(cost_ore::text, 'null') order by line_no) from public.sale_lines where sale_id = p_sale $$;
grant execute on function t.costs(uuid) to authenticated;

set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000982';
do $$
declare s uuid := '98000000-0000-0000-0000-000000000001'; tok text; r jsonb; sid uuid; rf jsonb; free_sale uuid;
begin
  tok := (select token from public.start_staff_session_by_code(s, '181818'));
  insert into t.vars values ('f_tok', tok);

  -- Two burgers with cheese, no onion: (1920 − 30) × 2 and 250 × 2.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('f_burger'), 'qty', 2,
    'extras', jsonb_build_array(t.v('f_cheese')), 'remove', jsonb_build_array('Onion'))));
  sid := (r->>'sale_id')::uuid;
  if t.costs(sid) <> array['item:3780', 'extra:500', 'remove:0'] then raise exception 'sale costs %', t.costs(sid); end if;
  perform public.pay_cash(tok, sid, 17000);
  insert into t.vars values ('f_sale', sid);

  -- Refunding one takes half the cost back.
  rf := public.create_refund(tok, sid, '[{"line_no":1,"qty":1}]'::jsonb, 'Changed mind', 'cash', t.v('f_mgr')::uuid, '282828');
  if t.costs((rf->>'refund_id')::uuid) <> array['item:1890', 'extra:250', 'remove:0'] then raise exception 'refund costs %', t.costs((rf->>'refund_id')::uuid); end if;

  -- Rounding once per line; a typed recipe with a leave-out has no cost and still sells; meals and gift cards.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('f_tiny'))));
  if t.costs((r->>'sale_id')::uuid) <> array['item:7'] then raise exception 'rounding %', t.costs((r->>'sale_id')::uuid); end if;
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('f_free'), 'remove', jsonb_build_array('Onion'))));
  free_sale := (r->>'sale_id')::uuid;
  if t.costs(free_sale) <> array['item:null', 'remove:0'] then raise exception 'free text %', t.costs(free_sale); end if;
  insert into t.vars values ('f_free_sale', free_sale);
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('f_meal'),
    'choices', jsonb_build_array(jsonb_build_object('slot_id', t.v('f_slot'), 'item_id', t.v('f_burger')))),
    jsonb_build_object('giftcard', jsonb_build_object('value_ore', 10000))));
  if t.costs((r->>'sale_id')::uuid) <> array['meal:0', 'choice:1920', 'giftcard:null'] then raise exception 'meal %', t.costs((r->>'sale_id')::uuid); end if;
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);

  -- Cashiers' X report has no cost in it.
  if (public.x_report(tok))::text like '%cost%' then raise exception 'x report shows cost'; end if;
end $$;
reset role;

-- The Food cost report, for managers.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000981';
do $$
declare s uuid := '98000000-0000-0000-0000-000000000001'; d date; rep jsonb;
begin
  perform t.unlock(s, 'manager');
  d := (select business_day from public.sales where id = t.v('f_sale')::uuid);
  rep := public.cost_report(s, d, d);
  if (rep->>'net_ex_vat_ore')::int <> 6800 or (rep->>'cost_ore')::int <> 2140 or (rep->>'gross_profit_ore')::int <> 4660
     or (rep->>'missing_lines')::int <> 0 then raise exception 'report %', rep; end if;
  if jsonb_array_length(rep->'days') <> 1 or (rep #>> '{days,0,cost_ore}')::int <> 2140 then raise exception 'days %', rep->'days'; end if;
  if (select (x->>'cost_ore')::int from jsonb_array_elements(rep->'items') x where x->>'name' = 'Buff Burger') <> 2140 then raise exception 'items %', rep->'items'; end if;

  -- A new price changes nothing already sold.
  perform public.save_ingredient(s, t.v('f_mince')::uuid, 'Buff mince', 'g', 1000, 99000, true);
  if (public.cost_report(s, d, d)->>'cost_ore')::int <> 2140 then raise exception 'old cost changed'; end if;

  perform t.expect_error(format('select public.cost_report(%L, %L, %L)', s, d, d - 1), 'the end date is before the start date');
  perform t.expect_error(format('select public.cost_report(%L, %L, %L)', s, d - 400, d), 'choose at most one year');
  insert into t.vars values ('f_day', d);
end $$;
reset role;

-- The typed-recipe burger, once paid, is counted as sold without a recorded cost.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000982';
select public.pay_cash(t.v('f_tok'), t.v('f_free_sale')::uuid, 5000);
select t.expect_error(format('select public.cost_report(%L, %L, %L)', '98000000-0000-0000-0000-000000000001', t.v('f_day'), t.v('f_day')), 'not allowed');
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000981';
do $$
declare rep jsonb;
begin
  rep := public.cost_report('98000000-0000-0000-0000-000000000001', t.v('f_day')::date, t.v('f_day')::date);
  if (rep->>'missing_lines')::int <> 1 or (rep->>'cost_ore')::int <> 2140 then raise exception 'missing %', rep; end if;
  if not (select (x->>'missing')::boolean from jsonb_array_elements(rep->'items') x where x->>'name' = 'Free Burger') then raise exception 'item not marked missing'; end if;
end $$;
reset role;
