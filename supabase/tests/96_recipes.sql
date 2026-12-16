-- Recipes and leave-outs ("No onion"): free lines under the item, checked against the item's recipe.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-000000000961','owner961@x'), ('00000000-0000-0000-0000-000000000962','till962@x');
insert into public.stores (id, name) values ('96000000-0000-0000-0000-000000000001','Recipe Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('96000000-0000-0000-0000-000000000001', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('96000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000961','owner', now()),
  ('96000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000962','till', now());

-- The recipe is read one ingredient per line; commas split too; duplicates (any case) count once.
do $$ begin
  if private.recipe_list(E' A \n\nB, b ,C') <> array['A','B','C'] then raise exception 'recipe_list wrong: %', private.recipe_list(E' A \n\nB, b ,C'); end if;
  if private.recipe_list('') <> '{}'::text[] or private.recipe_list(null) <> '{}'::text[] then raise exception 'empty recipe wrong'; end if;
end $$;

-- Owner: a burger with a recipe and an extra, fries with a comma recipe, a meal with the burger.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000961';
do $$
declare s uuid := '96000000-0000-0000-0000-000000000001'; c uuid; g uuid; burger uuid; fries uuid; meal uuid;
begin
  insert into t.vars values ('r_cash', public.upsert_staff(s, null, 'Cash96', t.role(s, 'cashier'), '161616', true));
  insert into t.vars values ('r_mgr', public.upsert_staff(s, null, 'Mgr96', t.role(s, 'manager'), '262626', true));
  perform t.unlock(s, 'manager');
  c := public.save_category(s, null, 'Burgers', 1, true);
  g := public.save_modifier_group(s, null, 'Extras', null, '[{"name":"Cheese","price_ore":500}]'::jsonb);
  burger := public.save_item(s, null, c, 'Buff Burger', 'item', 8500, true, 1, array[g], null);
  perform public.set_item_ingredients(s, burger, E'Smashed buff patty\nCheddar\nPickles\nOnion');
  fries := public.save_item(s, null, c, 'Fries', 'item', 3000, true, 2, null, null);
  perform public.set_item_ingredients(s, fries, 'Potato, Salt, salt');
  meal := public.save_item(s, null, c, 'Buff Meal', 'meal', 11000, true, 3, null,
    jsonb_build_array(jsonb_build_object('name','Burger','options',jsonb_build_array(jsonb_build_object('item_id',burger,'price_ore',0)))));
  insert into t.vars values ('r_burger', burger), ('r_fries', fries), ('r_meal', meal),
    ('r_cheese', (select id::text from public.modifiers where group_id = g)),
    ('r_slot', (select id::text from public.meal_slots where meal_item_id = meal));
end $$;
reset role;

create function t.rtok() returns text language sql stable as $$ select t.v('r_tok') $$;
grant execute on function t.rtok() to authenticated;

set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000962';
do $$
declare s uuid := '96000000-0000-0000-0000-000000000001'; tok text; r jsonb; sid uuid; rf jsonb; rid uuid; rep jsonb;
begin
  tok := (select token from public.start_staff_session_by_code(s, '161616'));
  insert into t.vars values ('r_tok', tok);

  -- Two burgers without onion and pickles: free lines right under the burger, spelled as in the recipe.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('r_burger'), 'qty', 2, 'remove', jsonb_build_array('onion', 'Pickles'))));
  sid := (r->>'sale_id')::uuid;
  if (r->>'total_ore')::int <> 17000 then raise exception 'total wrong: %', r; end if;
  if (select array_agg(line_no || ':' || line_type || ':' || name || ':' || qty || ':' || line_total_ore || ':' || coalesce(parent_line_no::text, '-') order by line_no)
      from public.sale_lines where sale_id = sid)
     <> array['1:item:Buff Burger:2:17000:-', '2:remove:Onion:2:0:1', '3:remove:Pickles:2:0:1']
    then raise exception 'lines wrong: %', (select array_agg(line_type || ':' || name order by line_no) from public.sale_lines where sale_id = sid); end if;
  insert into t.vars values ('r_sale', sid);

  -- With an extra: the extra first, then what is left out.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('r_burger'), 'qty', 1,
    'extras', jsonb_build_array(t.v('r_cheese')), 'remove', jsonb_build_array('Onion'))));
  if (select array_agg(line_type || ':' || name order by line_no) from public.sale_lines where sale_id = (r->>'sale_id')::uuid)
     <> array['item:Buff Burger', 'extra:Cheese', 'remove:Onion'] then raise exception 'extra + remove order wrong'; end if;
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);

  -- Only what is in the recipe, never twice, at most 20.
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', t.v('r_burger'), 'remove', jsonb_build_array('Bacon')))), 'that ingredient is not in the recipe any more');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', t.v('r_burger'), 'remove', jsonb_build_array('Onion', 'onion')))), 'the same ingredient was left out twice');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', t.v('r_burger'), 'remove', (select jsonb_agg('x' || i) from generate_series(1, 21) i)))),
    'at most 20 ingredients can be left out');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', t.v('r_burger'), 'remove', '"Onion"'::jsonb))), 'leave-outs must be a list');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    jsonb_build_array(jsonb_build_object('item_id', t.v('r_meal'), 'remove', jsonb_build_array('Onion'),
      'choices', jsonb_build_array(jsonb_build_object('slot_id', t.v('r_slot'), 'item_id', t.v('r_burger')))))), 'leave-outs go on the items inside a meal');

  -- A recipe written with commas: the recipe's spelling is kept.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('r_fries'), 'remove', jsonb_build_array('salt'))));
  if (select name from public.sale_lines where sale_id = (r->>'sale_id')::uuid and line_type = 'remove') <> 'Salt' then raise exception 'comma recipe wrong'; end if;
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);

  -- In a meal deal the leave-out sits under the chosen burger.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('r_meal'),
    'choices', jsonb_build_array(jsonb_build_object('slot_id', t.v('r_slot'), 'item_id', t.v('r_burger'), 'remove', jsonb_build_array('Cheddar'))))));
  if (select array_agg(line_no || ':' || line_type || ':' || name || ':' || coalesce(parent_line_no::text, '-') order by line_no) from public.sale_lines where sale_id = (r->>'sale_id')::uuid)
     <> array['1:meal:Buff Meal:-', '2:choice:Buff Burger:1', '3:remove:Cheddar:2'] then raise exception 'meal leave-out wrong'; end if;
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);

  -- Refunding one of the two burgers copies its leave-outs at the refunded quantity.
  perform public.pay_cash(tok, sid, 17000);
  rf := public.create_refund(tok, sid, '[{"line_no":1,"qty":1}]'::jsonb, 'Customer changed mind', 'cash', t.v('r_mgr')::uuid, '262626');
  rid := (rf->>'refund_id')::uuid;
  if (rf->>'total_ore')::int <> 8500 then raise exception 'refund total wrong: %', rf; end if;
  if (select array_agg(line_type || ':' || name || ':' || qty || ':' || coalesce(parent_line_no::text, '-') order by line_no) from public.sale_lines where sale_id = rid)
     <> array['item:Buff Burger:1:-', 'remove:Onion:1:1', 'remove:Pickles:1:1'] then raise exception 'refund lines wrong'; end if;
end $$;
reset role;

-- Reports: leave-outs are never counted as items sold; money is unchanged.
do $$
declare s uuid := '96000000-0000-0000-0000-000000000001'; rep jsonb;
begin
  rep := private.period_report(s, 0, 9223372036854775807);
  if exists (select 1 from jsonb_array_elements(rep->'items') x where x->>'line_type' = 'remove') then raise exception 'leave-outs in the items list: %', rep->'items'; end if;
  if (select (x->>'qty')::int from jsonb_array_elements(rep->'items') x where x->>'name' = 'Buff Burger') <> 1 then raise exception 'burger qty wrong: %', rep->'items'; end if;
  if (rep->>'net_ore')::int <> 8500 then raise exception 'net wrong: %', rep->>'net_ore'; end if;
end $$;

-- Nobody outside calls the helpers.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000962';
select t.expect_error('select private.recipe_list(''a'')', 'permission denied');
select t.expect_error($$select private.remove_lines(null, null, '[]', 1, 1, 1)$$, 'permission denied');
reset role;
