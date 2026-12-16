-- Ingredients and recipes with amounts: cost per item and extra, recipe text kept in sync, admin only.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-000000000971','owner971@x'), ('00000000-0000-0000-0000-000000000972','till972@x');
insert into public.stores (id, name) values ('97000000-0000-0000-0000-000000000001','Cost Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('97000000-0000-0000-0000-000000000001', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('97000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000971','owner', now()),
  ('97000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000972','till', now());

set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000971';
do $$
declare s uuid := '97000000-0000-0000-0000-000000000001'; c uuid; g uuid; burger uuid; meal uuid; plain uuid;
  mince uuid; bun uuid; ched uuid; onion uuid; cheese uuid; spare uuid; x text; lines jsonb;
begin
  perform public.upsert_staff(s, null, 'Mgr97', t.role(s, 'manager'), '272727', true);
  perform t.unlock(s, 'manager');
  c := public.save_category(s, null, 'Burgers', 1, true);
  g := public.save_modifier_group(s, null, 'Extras', null, '[{"name":"Cheese","price_ore":0},{"name":"Sauce","price_ore":0}]'::jsonb);
  burger := public.save_item(s, null, c, 'Buff Burger', 'item', 8500, true, 1, array[g], null);
  plain := public.save_item(s, null, c, 'Plain', 'item', 1000, true, 2, null, null);
  meal := public.save_item(s, null, c, 'Meal', 'meal', 9900, true, 3, null,
    jsonb_build_array(jsonb_build_object('name','Burger','options',jsonb_build_array(jsonb_build_object('item_id',burger,'price_ore',0)))));
  mince := public.save_ingredient(s, null, 'Buff mince', 'g', 1000, 12000, true);
  bun := public.save_ingredient(s, null, 'Bun', 'pcs', 48, 9600, true);
  ched := public.save_ingredient(s, null, 'Cheddar', 'pcs', 10, 2500, true);
  onion := public.save_ingredient(s, null, 'Onion', 'g', 1000, 1500, true);
  cheese := (select id from public.modifiers where group_id = g and name = 'Cheese');

  -- The burger's cost and its recipe text, in recipe order.
  perform public.set_item_recipe(s, burger, jsonb_build_array(
    jsonb_build_object('ingredient_id', mince, 'qty', 120), jsonb_build_object('ingredient_id', bun, 'qty', 1),
    jsonb_build_object('ingredient_id', ched, 'qty', 1), jsonb_build_object('ingredient_id', onion, 'qty', 20)));
  if (select ingredients from public.menu_items where id = burger) <> E'Buff mince\nBun\nCheddar\nOnion' then raise exception 'recipe text wrong'; end if;
  perform public.set_modifier_recipe(s, cheese, jsonb_build_array(jsonb_build_object('ingredient_id', ched, 'qty', 1)));
  insert into t.vars values ('i_burger', burger), ('i_cheese', cheese), ('i_plain', plain),
    ('i_sauce', (select id::text from public.modifiers where group_id = g and name = 'Sauce'));

  -- Renaming keeps every recipe in sync.
  perform public.save_ingredient(s, onion, 'Red onion', 'g', 1000, 1500, true);
  if (select ingredients from public.menu_items where id = burger) <> E'Buff mince\nBun\nCheddar\nRed onion' then raise exception 'rename not synced'; end if;

  -- Errors.
  perform t.expect_error(format('select public.save_ingredient(%L, null, %L, %L, 1, 1, true)', s, 'BUN', 'pcs'), 'an ingredient with that name already exists');
  perform t.expect_error(format('select public.save_ingredient(%L, null, %L, %L, 1, 1, true)', s, 'Salt', 'kg'), 'choose g, ml or pcs');
  perform t.expect_error(format('select public.delete_ingredient(%L, %L)', s, bun), 'that ingredient is used in a recipe; switch it off instead');
  spare := public.save_ingredient(s, null, 'Spare', 'g', 1, 1, true);
  perform public.delete_ingredient(s, spare);
  if exists (select 1 from public.ingredients where id = spare) then raise exception 'delete did not delete'; end if;
  perform t.expect_error(format('select public.set_item_recipe(%L, %L, %L)', s, burger,
    jsonb_build_array(jsonb_build_object('ingredient_id', bun, 'qty', 1), jsonb_build_object('ingredient_id', bun, 'qty', 2))), 'the same ingredient is in the recipe twice');
  perform t.expect_error(format('select public.set_item_recipe(%L, %L, %L)', s, meal,
    jsonb_build_array(jsonb_build_object('ingredient_id', bun, 'qty', 1))), 'meal deals have no recipe of their own');
  lines := '[]'::jsonb;
  for i in 1..31 loop
    lines := lines || jsonb_build_object('ingredient_id', public.save_ingredient(s, null, 'Many ' || i, 'g', 1, 1, true), 'qty', 1);
  end loop;
  perform t.expect_error(format('select public.set_item_recipe(%L, %L, %L)', s, plain, lines), 'at most 30 ingredients in one recipe');
  lines := '[]'::jsonb;
  for i in 1..9 loop
    lines := lines || jsonb_build_object('ingredient_id', public.save_ingredient(s, null, 'Long ingredient name number ' || i || ' xxxxxxx', 'g', 1, 1, true), 'qty', 1);
  end loop;
  perform t.expect_error(format('select public.set_item_recipe(%L, %L, %L)', s, plain, lines), 'the recipe is too long');

  -- An empty recipe removes the lines and keeps the typed text.
  perform public.set_item_ingredients(s, plain, 'Typed by hand');
  perform public.set_item_recipe(s, plain, jsonb_build_array(jsonb_build_object('ingredient_id', bun, 'qty', 1)));
  perform public.set_item_recipe(s, plain, '[]'::jsonb);
  if exists (select 1 from public.item_ingredients where item_id = plain) then raise exception 'lines not removed'; end if;
  if (select ingredients from public.menu_items where id = plain) <> 'Bun' then raise exception 'text should stay as it was: %', (select ingredients from public.menu_items where id = plain); end if;
  if not exists (select 1 from public.audit_log where store_id = s and action = 'item_recipe') then raise exception 'not audited'; end if;
end $$;
reset role;

-- Costs (helpers only the database itself may call).
do $$ begin
  if private.item_cost(t.v('i_burger')::uuid) <> 1920 then raise exception 'item_cost %', private.item_cost(t.v('i_burger')::uuid); end if;
  if private.modifier_cost(t.v('i_cheese')::uuid) <> 250 then raise exception 'modifier_cost %', private.modifier_cost(t.v('i_cheese')::uuid); end if;
  if private.modifier_cost(t.v('i_sauce')::uuid) <> 0 then raise exception 'empty modifier should cost 0'; end if;
  if private.item_cost(t.v('i_plain')::uuid) is not null then raise exception 'item without lines should have no cost'; end if;
end $$;

-- At most 200 ingredients per shop.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000971';
do $$
declare s uuid := '97000000-0000-0000-0000-000000000001'; n int;
begin
  n := (select count(*) from public.ingredients where store_id = s);
  for i in n + 1 .. 200 loop perform public.save_ingredient(s, null, 'Filler ' || i, 'g', 1, 1, true); end loop;
  perform t.expect_error(format('select public.save_ingredient(%L, null, %L, %L, 1, 1, true)', s, 'One too many', 'g'), 'at most 200 ingredients');
end $$;
reset role;

-- A till sign-in sees no ingredients and can't change them.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000972';
do $$
begin
  if (select count(*) from public.ingredients) <> 0 or (select count(*) from public.item_ingredients) <> 0
     or (select count(*) from public.modifier_ingredients) <> 0 then raise exception 'till can read ingredients'; end if;
end $$;
select t.expect_error($$select public.save_ingredient('97000000-0000-0000-0000-000000000001', null, 'X', 'g', 1, 1, true)$$, 'not allowed');
select t.expect_error($$select private.item_cost(null)$$, 'permission denied');
reset role;

-- Like the older tables: signed-out visitors get nothing, signed-in users may only read (rows still filtered).
do $$
declare t text;
begin
  foreach t in array array['ingredients','item_ingredients','modifier_ingredients'] loop
    if has_table_privilege('anon', 'public.' || t, 'select, insert, update, delete') then raise exception 'anon has rights on %', t; end if;
    if has_table_privilege('authenticated', 'public.' || t, 'insert, update, delete, truncate') then raise exception 'authenticated can write %', t; end if;
    if not has_table_privilege('authenticated', 'public.' || t, 'select') then raise exception 'authenticated cannot read %', t; end if;
  end loop;
end $$;
