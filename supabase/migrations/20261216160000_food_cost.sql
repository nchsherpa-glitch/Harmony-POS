-- Ingredients and food cost: what the shop buys (price excl. moms), how much of each goes into each menu item and extra,
-- and the food cost of every new sale line. Only managers and the owner (back office unlocked) see any of it.

-- ===== 1. Ingredients and recipe lines =====
create table public.ingredients (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  name text not null check (char_length(name) between 1 and 40),
  unit text not null check (unit in ('g','ml','pcs')),
  pack_qty numeric not null check (pack_qty between 0.001 and 100000),
  pack_price_ore int not null check (pack_price_ore between 0 and 10000000),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index ingredients_store_name on public.ingredients (store_id, lower(name));

create table public.item_ingredients (
  store_id uuid not null references public.stores(id),
  item_id uuid not null references public.menu_items(id) on delete cascade,
  ingredient_id uuid not null references public.ingredients(id),
  qty numeric not null check (qty between 0.001 and 100000),
  sort int not null default 0,
  primary key (item_id, ingredient_id)
);
create index on public.item_ingredients (ingredient_id);

create table public.modifier_ingredients (
  store_id uuid not null references public.stores(id),
  modifier_id uuid not null references public.modifiers(id) on delete cascade,
  ingredient_id uuid not null references public.ingredients(id),
  qty numeric not null check (qty between 0.001 and 100000),
  sort int not null default 0,
  primary key (modifier_id, ingredient_id)
);
create index on public.modifier_ingredients (ingredient_id);

alter table public.ingredients enable row level security;
alter table public.item_ingredients enable row level security;
alter table public.modifier_ingredients enable row level security;
create policy ingredients_select on public.ingredients for select to authenticated using (private.is_store_admin(store_id));
create policy item_ingredients_select on public.item_ingredients for select to authenticated using (private.is_store_admin(store_id));
create policy modifier_ingredients_select on public.modifier_ingredients for select to authenticated using (private.is_store_admin(store_id));
grant select on public.ingredients, public.item_ingredients, public.modifier_ingredients to authenticated;

-- ===== 2. Helpers and writes =====
-- Cost of one of the item (unrounded øre); null when it has no ingredient lines.
create function private.item_cost(p_item uuid) returns numeric
language sql stable security definer set search_path = '' as $$
  select sum(l.qty * i.pack_price_ore / i.pack_qty)
  from public.item_ingredients l join public.ingredients i on i.id = l.ingredient_id
  where l.item_id = p_item
$$;

-- Cost of one of the extra (unrounded øre); 0 when it has no ingredient lines.
create function private.modifier_cost(p_modifier uuid) returns numeric
language sql stable security definer set search_path = '' as $$
  select coalesce(sum(l.qty * i.pack_price_ore / i.pack_qty), 0)
  from public.modifier_ingredients l join public.ingredients i on i.id = l.ingredient_id
  where l.modifier_id = p_modifier
$$;

-- An item with ingredient lines shows their names (recipe order) to guests, the kitchen and "Leave out".
create function private.refresh_recipe_text(p_item uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_text text;
begin
  select string_agg(i.name, E'\n' order by l.sort, i.name) into v_text
  from public.item_ingredients l join public.ingredients i on i.id = l.ingredient_id where l.item_id = p_item;
  if v_text is null then return; end if;
  if char_length(v_text) > 300 then raise exception 'the recipe is too long'; end if;
  update public.menu_items set ingredients = v_text where id = p_item;
end $$;

create function public.save_ingredient(p_store uuid, p_id uuid, p_name text, p_unit text, p_pack_qty numeric,
  p_pack_price_ore int, p_active boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_name text := btrim(coalesce(p_name, '')); v_id uuid; v_item uuid;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  if char_length(v_name) not between 1 and 40 then raise exception 'an ingredient name must be 1 to 40 letters'; end if;
  if p_unit is null or p_unit not in ('g','ml','pcs') then raise exception 'choose g, ml or pcs'; end if;
  if p_pack_qty is null or p_pack_qty < 0.001 or p_pack_qty > 100000 then raise exception 'the pack size must be between 0,001 and 100.000'; end if;
  if p_pack_price_ore is null or p_pack_price_ore < 0 or p_pack_price_ore > 10000000 then raise exception 'the price must be between 0 and 100.000 kr.'; end if;
  if exists (select 1 from public.ingredients i where i.store_id = p_store and lower(i.name) = lower(v_name) and i.id is distinct from p_id) then
    raise exception 'an ingredient with that name already exists';
  end if;
  if p_id is null then
    if (select count(*) from public.ingredients i where i.store_id = p_store) >= 200 then raise exception 'at most 200 ingredients'; end if;
    insert into public.ingredients (store_id, name, unit, pack_qty, pack_price_ore, active)
    values (p_store, v_name, p_unit, p_pack_qty, p_pack_price_ore, coalesce(p_active, true)) returning id into v_id;
  else
    update public.ingredients set name = v_name, unit = p_unit, pack_qty = p_pack_qty, pack_price_ore = p_pack_price_ore,
      active = coalesce(p_active, true)
    where id = p_id and store_id = p_store returning id into v_id;
    if v_id is null then raise exception 'ingredient not found'; end if;
    for v_item in select l.item_id from public.item_ingredients l where l.ingredient_id = v_id loop
      perform private.refresh_recipe_text(v_item);
    end loop;
  end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'ingredient_saved', 'ingredient', v_id::text, jsonb_build_object('name', v_name, 'unit', p_unit,
    'pack_qty', p_pack_qty, 'pack_price_ore', p_pack_price_ore, 'active', coalesce(p_active, true)));
  return v_id;
end $$;

create function public.delete_ingredient(p_store uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  if exists (select 1 from public.item_ingredients l where l.ingredient_id = p_id)
     or exists (select 1 from public.modifier_ingredients l where l.ingredient_id = p_id) then
    raise exception 'that ingredient is used in a recipe; switch it off instead';
  end if;
  delete from public.ingredients where id = p_id and store_id = p_store;
  if not found then raise exception 'ingredient not found'; end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'ingredient_deleted', 'ingredient', p_id::text, '{}'::jsonb);
end $$;

-- Checks recipe lines [{ingredient_id, qty}] for this shop; returns them numbered in the given order.
create function private.recipe_lines(p_store uuid, p_lines jsonb) returns table (ingredient_id uuid, qty numeric, sort int)
language plpgsql stable security definer set search_path = '' as $$
declare v_l jsonb; v_seen uuid[] := '{}'; v_id uuid; v_qty numeric; n int := 0;
begin
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' then raise exception 'recipe lines must be a list'; end if;
  if jsonb_array_length(p_lines) > 30 then raise exception 'at most 30 ingredients in one recipe'; end if;
  for v_l in select * from jsonb_array_elements(p_lines) loop
    v_id := (v_l->>'ingredient_id')::uuid; v_qty := (v_l->>'qty')::numeric;
    if not exists (select 1 from public.ingredients i where i.id = v_id and i.store_id = p_store) then raise exception 'ingredient not found'; end if;
    if v_qty is null or v_qty < 0.001 or v_qty > 100000 then raise exception 'an amount must be between 0,001 and 100.000'; end if;
    if v_id = any(v_seen) then raise exception 'the same ingredient is in the recipe twice'; end if;
    v_seen := v_seen || v_id; n := n + 1;
    ingredient_id := v_id; qty := v_qty; sort := n; return next;
  end loop;
end $$;

create function public.set_item_recipe(p_store uuid, p_item uuid, p_lines jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare v_kind text;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  select mi.kind into v_kind from public.menu_items mi where mi.id = p_item and mi.store_id = p_store;
  if v_kind is null then raise exception 'menu item not found'; end if;
  if v_kind = 'meal' and jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) > 0 then raise exception 'meal deals have no recipe of their own'; end if;
  delete from public.item_ingredients where item_id = p_item;
  insert into public.item_ingredients (store_id, item_id, ingredient_id, qty, sort)
  select p_store, p_item, r.ingredient_id, r.qty, r.sort from private.recipe_lines(p_store, coalesce(p_lines, '[]'::jsonb)) r;
  perform private.refresh_recipe_text(p_item);
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'item_recipe', 'menu_item', p_item::text, jsonb_build_object('lines', coalesce(p_lines, '[]'::jsonb)));
end $$;

create function public.set_modifier_recipe(p_store uuid, p_modifier uuid, p_lines jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  if not exists (select 1 from public.modifiers md where md.id = p_modifier and md.store_id = p_store) then raise exception 'extra not found'; end if;
  delete from public.modifier_ingredients where modifier_id = p_modifier;
  insert into public.modifier_ingredients (store_id, modifier_id, ingredient_id, qty, sort)
  select p_store, p_modifier, r.ingredient_id, r.qty, r.sort from private.recipe_lines(p_store, coalesce(p_lines, '[]'::jsonb)) r;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'modifier_recipe', 'modifier', p_modifier::text, jsonb_build_object('lines', coalesce(p_lines, '[]'::jsonb)));
end $$;

-- ===== 3. Who may call what (recipes) =====
revoke all on function private.item_cost(uuid), private.modifier_cost(uuid), private.refresh_recipe_text(uuid),
  private.recipe_lines(uuid, jsonb) from public, anon, authenticated;
revoke all on function public.save_ingredient(uuid, uuid, text, text, numeric, int, boolean), public.delete_ingredient(uuid, uuid),
  public.set_item_recipe(uuid, uuid, jsonb), public.set_modifier_recipe(uuid, uuid, jsonb) from public, anon;
grant execute on function public.save_ingredient(uuid, uuid, text, text, numeric, int, boolean), public.delete_ingredient(uuid, uuid),
  public.set_item_recipe(uuid, uuid, jsonb), public.set_modifier_recipe(uuid, uuid, jsonb) to authenticated;
