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


-- ===== 4. Each sale line keeps its food cost (null = not recorded: sold before costs, or an item without ingredients) =====
alter table public.sale_lines add column cost_ore int check (cost_ore >= 0);

-- Cost of one of the named ingredient in this item's recipe (0 when the recipe has no such line).
create function private.ingredient_cost(p_item uuid, p_name text) returns numeric
language sql stable security definer set search_path = '' as $$
  select coalesce(sum(l.qty * i.pack_price_ore / i.pack_qty), 0)
  from public.item_ingredients l join public.ingredients i on i.id = l.ingredient_id
  where l.item_id = p_item and lower(i.name) = lower(p_name)
$$;

-- The order's lines with cost_ore added: items and meal choices cost their recipe minus what was left out (null without
-- ingredient lines), extras their recipe (0 without), meal and leave-out lines 0, gift cards null. Rounded once per line.
create function private.with_costs(p_lines jsonb) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(l || jsonb_build_object('cost_ore',
    case l->>'line_type'
      when 'item' then (select case when c is null then null else greatest(0, round((c - coalesce((
          select sum(private.ingredient_cost((l->>'item_id')::uuid, r->>'name')) from jsonb_array_elements(p_lines) r
          where r->>'line_type' = 'remove' and (r->>'parent_line_no')::int = (l->>'line_no')::int), 0)) * (l->>'qty')::int))::int end
        from (select private.item_cost((l->>'item_id')::uuid) as c) x)
      when 'choice' then (select case when c is null then null else greatest(0, round((c - coalesce((
          select sum(private.ingredient_cost((l->>'item_id')::uuid, r->>'name')) from jsonb_array_elements(p_lines) r
          where r->>'line_type' = 'remove' and (r->>'parent_line_no')::int = (l->>'line_no')::int), 0)) * (l->>'qty')::int))::int end
        from (select private.item_cost((l->>'item_id')::uuid) as c) x)
      when 'extra' then round(private.modifier_cost((l->>'modifier_id')::uuid) * (l->>'qty')::int)::int
      when 'meal' then 0
      when 'remove' then 0
      else null end) order by (l->>'line_no')::int), '[]'::jsonb)
  from jsonb_array_elements(p_lines) l
$$;

-- ===== 5. Selling stores the cost; refunds take back their share =====
create or replace function public.create_sale(p_token text, p_dine text, p_lines jsonb, p_discounts jsonb default '[]'::jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_staff record; v_store uuid; v_lines jsonb := '[]'::jsonb; v_line jsonb; v_item record; v_opt record; v_slot record;
  v_choice jsonb; v_extra jsonb; n int := 0; v_parent int; v_qty int; v_total int := 0; v_rate numeric; v_vat int;
  v_day date; v_no int; v_sale uuid; v_cnt int;
  v_top int[] := '{}'; v_d jsonb; v_disc jsonb := '[]'::jsonb; v_pre record; v_vch public.vouchers; v_prob text;
  v_seen_v uuid[] := '{}'; v_at int;
  v_disc_total int := 0; v_seen_p text[] := '{}';
  v_pos int[] := '{}'; v_all_top int[] := '{}'; v_cards jsonb := '[]'::jsonb; v_gift int := 0; v_gv int; v_gu date;
  v_raw text; v_card uuid; v_c jsonb; v_choice_no int;
begin
  select * into v_staff from private.session_staff(p_token);
  v_store := v_staff.store_id;
  if p_dine not in ('eat_in','takeaway') then raise exception 'choose eat in or takeaway'; end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'the order is empty';
  end if;
  if jsonb_array_length(p_lines) > 100 then raise exception 'too many lines in one order'; end if;
  p_discounts := coalesce(p_discounts, '[]'::jsonb);
  if jsonb_typeof(p_discounts) <> 'array' then raise exception 'discounts must be a list'; end if;
  if jsonb_array_length(p_discounts) > 5 then raise exception 'at most 5 discounts on one order'; end if;
  v_day := private.business_day_at(v_store, now());

  for v_line in select * from jsonb_array_elements(p_lines) loop
    -- A gift card: a line of its own, no moms, no discounts; its card is made below once the sale exists.
    if v_line ? 'giftcard' then
      v_gv := (v_line #>> '{giftcard,value_ore}')::int;
      if v_gv is null or v_gv < 100 or v_gv > 1000000 then raise exception 'a gift card value must be between 1 and 10.000 kr.'; end if;
      v_gu := coalesce(nullif(v_line #>> '{giftcard,valid_until}', '')::date, (v_day + interval '3 years')::date);
      if v_gu < v_day or v_gu > v_day + interval '10 years' then
        raise exception 'choose a valid-until date from today up to 10 years ahead';
      end if;
      n := n + 1; v_all_top := v_all_top || n; v_pos := v_pos || 0;
      v_lines := v_lines || jsonb_build_object('line_no', n, 'parent_line_no', null, 'line_type', 'giftcard', 'item_id', null,
        'name', 'Gift card', 'qty', 1, 'unit_price_ore', v_gv, 'line_total_ore', v_gv);
      v_cards := v_cards || jsonb_build_object('line_no', n, 'value_ore', v_gv, 'valid_until', v_gu);
      if jsonb_array_length(v_cards) > 5 then raise exception 'at most 5 gift cards on one order'; end if;
      continue;
    end if;
    v_qty := coalesce((v_line->>'qty')::int, 1);
    if v_qty < 1 or v_qty > 99 then raise exception 'quantity must be between 1 and 99'; end if;
    select mi.id, mi.name, mi.kind, mi.price_ore, mi.active into v_item
    from public.menu_items mi where mi.id = (v_line->>'item_id')::uuid and mi.store_id = v_store;
    if not found then raise exception 'an item in this order is no longer on the menu'; end if;
    if not v_item.active then raise exception '% is sold out', v_item.name; end if;

    n := n + 1; v_parent := n; v_top := v_top || n; v_all_top := v_all_top || n; v_pos := v_pos || n;
    v_lines := v_lines || jsonb_build_object('line_no', n, 'parent_line_no', null, 'line_type', v_item.kind, 'item_id', v_item.id,
      'name', v_item.name, 'qty', v_qty, 'unit_price_ore', v_item.price_ore, 'line_total_ore', v_item.price_ore * v_qty);

    if v_item.kind = 'item' then
      if jsonb_array_length(coalesce(v_line->'choices', '[]'::jsonb)) > 0 then raise exception 'only meal deals have choices'; end if;
      v_extra := private.extras_lines(v_store, v_item.id, v_line->'extras', v_parent, n, v_qty);
      v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);
      v_extra := private.remove_lines(v_store, v_item.id, v_line->'remove', v_parent, n, v_qty);
      v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);
    else
      if jsonb_array_length(coalesce(v_line->'extras', '[]'::jsonb)) > 0 then raise exception 'extras go on the items inside a meal'; end if;
      if v_line->'remove' is not null and v_line->'remove' <> '[]'::jsonb then raise exception 'leave-outs go on the items inside a meal'; end if;
      select count(*) into v_cnt from public.meal_slots s where s.meal_item_id = v_item.id;
      if jsonb_array_length(coalesce(v_line->'choices', '[]'::jsonb)) <> v_cnt then
        raise exception 'please make one choice for every step of %', v_item.name;
      end if;
      for v_slot in select s.id, s.name from public.meal_slots s where s.meal_item_id = v_item.id order by s.sort loop
        v_choice := null;
        select c into v_choice from jsonb_array_elements(v_line->'choices') c where (c->>'slot_id')::uuid = v_slot.id;
        if v_choice is null then raise exception 'please choose the % for %', lower(v_slot.name), v_item.name; end if;
        select o.price_ore, mi.id, mi.name, mi.active into v_opt
        from public.meal_slot_options o join public.menu_items mi on mi.id = o.item_id
        where o.slot_id = v_slot.id and o.item_id = (v_choice->>'item_id')::uuid;
        if not found then raise exception 'that choice is not part of %', v_item.name; end if;
        if not v_opt.active then raise exception '% is sold out', v_opt.name; end if;
        n := n + 1;
        v_lines := v_lines || jsonb_build_object('line_no', n, 'parent_line_no', v_parent, 'line_type', 'choice', 'item_id', v_opt.id,
          'slot_name', v_slot.name, 'name', v_opt.name, 'qty', v_qty, 'unit_price_ore', v_opt.price_ore,
          'line_total_ore', v_opt.price_ore * v_qty);
        v_choice_no := n;
        v_extra := private.extras_lines(v_store, v_opt.id, v_choice->'extras', v_choice_no, n, v_qty);
        v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);
        v_extra := private.remove_lines(v_store, v_opt.id, v_choice->'remove', v_choice_no, n, v_qty);
        v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);
      end loop;
    end if;
  end loop;

  -- Discounts: check each one, then let private.discount_amounts work out the money.
  for v_d in select * from jsonb_array_elements(p_discounts) loop
    -- 'line' is the item's position in p_lines (1 = first); from here on v_at counts food items only.
    v_at := (v_d->>'line')::int;
    if v_at is not null then
      if v_at < 1 or v_at > array_length(v_pos, 1) or v_pos[v_at] = 0 then raise exception 'choose the item for this discount'; end if;
      v_at := array_position(v_top, v_pos[v_at]);
    end if;
    case v_d->>'source'
    when 'preset' then
      select d.id, d.name, d.kind, d.value, d.applies, d.active into v_pre
      from public.discounts d where d.id = (v_d->>'discount_id')::uuid and d.store_id = v_store;
      if not found then raise exception 'that discount is no longer available'; end if;
      if not v_pre.active then raise exception 'that discount is switched off'; end if;
      if v_pre.applies = 'item' and v_at is null then raise exception 'choose the item for this discount'; end if;
      if v_pre.applies = 'order' and v_at is not null then raise exception 'that discount is for the whole order'; end if;
      if (v_pre.id::text || '@' || coalesce(v_at, 0)) = any(v_seen_p) then raise exception 'that discount is already on this order'; end if;
      v_seen_p := v_seen_p || (v_pre.id::text || '@' || coalesce(v_at, 0));
      v_disc := v_disc || jsonb_build_object('source', 'preset', 'ref_id', v_pre.id, 'name', v_pre.name, 'kind', v_pre.kind,
        'value', v_pre.value, 'line', v_at);
    when 'custom' then
      raise exception 'only discounts set up in the back office can be used';
    when 'voucher' then
      if v_at is not null then raise exception 'a voucher is for the whole order'; end if;
      v_vch := private.find_voucher(v_store, v_d->>'code');
      if v_vch.id is null then raise exception 'that voucher code is not known'; end if;
      if v_vch.id = any(v_seen_v) then raise exception 'that voucher is already on this order'; end if;
      v_seen_v := v_seen_v || v_vch.id;
      perform 1 from public.vouchers v where v.id = v_vch.id for update;  -- one till at a time counts its uses
      v_prob := private.voucher_problem(v_vch);
      if v_prob = 'off' then raise exception 'that voucher is switched off'; end if;
      if v_prob = 'expired' then raise exception 'that voucher has expired'; end if;
      if v_prob = 'used_up' then raise exception 'that voucher has been used up'; end if;
      v_disc := v_disc || jsonb_build_object('source', 'voucher', 'ref_id', v_vch.id, 'name', v_vch.name, 'kind', v_vch.kind,
        'value', v_vch.value, 'line', null);
    else raise exception 'unknown kind of discount';
    end case;
  end loop;

  -- Food and gift cards apart: discounts and moms are on the food only.
  select coalesce(sum((l->>'line_total_ore')::int) filter (where l->>'line_type' <> 'giftcard'), 0),
         coalesce(sum((l->>'line_total_ore')::int) filter (where l->>'line_type' = 'giftcard'), 0)
    into v_total, v_gift from jsonb_array_elements(v_lines) l;
  if jsonb_array_length(v_disc) > 0 then
    v_d := private.discount_amounts(
      (select array_agg((select coalesce(sum((l->>'line_total_ore')::int), 0)::int from jsonb_array_elements(v_lines) l
                         where (l->>'line_no')::int >= v_top[i]
                           and (l->>'line_no')::int < coalesce((select min(x) from unnest(v_all_top) x where x > v_top[i]), 2147483647))
                        order by i)::int[] from generate_subscripts(v_top, 1) i),
      v_disc);
    -- Each top-level line keeps its share, so a refund can give back exactly what was paid.
    select coalesce(jsonb_agg(case when l->>'parent_line_no' is null and l->>'line_type' <> 'giftcard'
             then l || jsonb_build_object('discount_ore', (v_d->'per_line'->>(array_position(v_top, (l->>'line_no')::int) - 1))::int)
             else l end order by (l->>'line_no')::int), '[]'::jsonb)
      into v_lines from jsonb_array_elements(v_lines) l;
    v_disc_total := (select sum(x::int) from jsonb_array_elements_text(v_d->'per_line') x);
  end if;
  v_total := v_total - v_disc_total;
  select s.tax_rate into v_rate from public.settings s where s.store_id = v_store;
  v_rate := coalesce(v_rate, 0);
  v_vat := round(v_total * v_rate / (100 + v_rate));
  v_total := v_total + v_gift;

  insert into public.order_counters (store_id, business_day, last_no) values (v_store, v_day, 1)
  on conflict (store_id, business_day) do update set last_no = public.order_counters.last_no + 1
  returning last_no into v_no;

  insert into public.sales (store_id, business_day, order_no, staff_id, user_id, dine, total_ore, vat_rate, vat_ore)
  values (v_store, v_day, v_no, v_staff.staff_id, auth.uid(), p_dine, v_total, v_rate, v_vat)
  returning id into v_sale;

  v_lines := private.with_costs(v_lines);
  insert into public.sale_lines (sale_id, store_id, line_no, parent_line_no, line_type, item_id, modifier_id, slot_name, name, qty,
    unit_price_ore, line_total_ore, discount_ore, cost_ore)
  select v_sale, v_store, r.line_no, r.parent_line_no, r.line_type, r.item_id, r.modifier_id, r.slot_name, r.name, r.qty,
    r.unit_price_ore, r.line_total_ore, coalesce(r.discount_ore, 0), r.cost_ore
  from jsonb_to_recordset(v_lines) as r(line_no int, parent_line_no int, line_type text, item_id uuid, modifier_id uuid,
    slot_name text, name text, qty int, unit_price_ore int, line_total_ore int, discount_ore int, cost_ore int);

  for v_c in select * from jsonb_array_elements(v_cards) loop
    v_raw := private.new_code8(v_store, 'giftcard:');
    insert into public.gift_cards (store_id, value_ore, valid_until, code_last4, sold_sale_id, sold_line_no)
    values (v_store, (v_c->>'value_ore')::int, (v_c->>'valid_until')::date, right(v_raw, 4), v_sale, (v_c->>'line_no')::int)
    returning id into v_card;
    insert into private.gift_card_codes (card_id, store_id, code, lookup)
    values (v_card, v_store, 'HGC-' || substr(v_raw, 1, 4) || '-' || substr(v_raw, 5, 4), private.code_fingerprint(v_store, 'giftcard:' || v_raw));
  end loop;

  insert into public.sale_discounts (sale_id, store_id, n, line_no, source, ref_id, name, kind, value, amount_ore, approved_by)
  select v_sale, v_store, k.i::int, v_top[(k.d->>'line')::int], k.d->>'source', (k.d->>'ref_id')::uuid, k.d->>'name', k.d->>'kind',
    (k.d->>'value')::int, (v_d->'amounts'->>(k.i::int - 1))::int, (k.d->>'approved_by')::uuid
  from jsonb_array_elements(v_disc) with ordinality k(d, i);

  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_store, v_staff.staff_id, 'sale_created', 'sale', v_sale::text, jsonb_build_object('order_no', v_no, 'total_ore', v_total, 'discount_ore', v_disc_total, 'gift_cards', jsonb_array_length(v_cards)));
  return jsonb_build_object('sale_id', v_sale, 'order_no', v_no, 'total_ore', v_total, 'vat_ore', v_vat, 'business_day', v_day,
    'discount_ore', v_disc_total);
end $$;

create or replace function public.create_refund(p_token text, p_sale uuid, p_lines jsonb, p_reason text, p_method text,
                                     p_manager uuid, p_manager_pin text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_staff record; v_orig record; v_mgr record; v_req jsonb; v_line record; v_done int; v_qty int; v_seen int[] := '{}';
  v_out jsonb := '[]'::jsonb; v_map jsonb; n int := 0; d record; v_total int; v_vat int; v_day date; v_no int; v_refund uuid;
  v_card record; v_res record; v_card_left int; v_ext text; v_ddone int; v_share jsonb := '{}'::jsonb;
  v_gc_lines int[] := '{}'; v_gc record; v_food int; v_rest int; v_back jsonb := '[]'::jsonb; v_take int; v_left int; m record;
begin
  select * into v_staff from private.session_staff(p_token);
  p_reason := trim(coalesce(p_reason, ''));
  if length(p_reason) < 3 or length(p_reason) > 200 then raise exception 'give a short reason for the refund'; end if;
  if p_method is null or p_method not in ('cash', 'card') then raise exception 'choose how the money goes back: cash or card'; end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'choose what to refund';
  end if;
  if jsonb_array_length(p_lines) > 100 then raise exception 'too many lines'; end if;

  select s.id, s.store_id, s.kind, s.status, s.dine, s.vat_rate, s.order_no, s.business_day into v_orig from public.sales s
  where s.id = p_sale and s.store_id = v_staff.store_id for update;  -- one refund of the same order at a time
  if not found then raise exception 'order not found'; end if;
  if v_orig.kind <> 'sale' or v_orig.status <> 'paid' then raise exception 'only a paid sale can be refunded'; end if;

  -- What may still be refunded, per top-level line.
  for v_req in select * from jsonb_array_elements(p_lines) loop
    v_qty := (v_req ->> 'qty')::int;
    select l.line_no, l.qty, l.discount_ore, l.line_type into v_line from public.sale_lines l
    where l.sale_id = p_sale and l.line_no = (v_req ->> 'line_no')::int and l.parent_line_no is null;
    if not found then raise exception 'that item is not part of this order'; end if;
    if v_line.line_no = any(v_seen) then raise exception 'the same item was chosen twice'; end if;
    v_seen := v_seen || v_line.line_no;
    select coalesce(sum((x ->> 'qty')::int), 0), coalesce(sum((x ->> 'discount_ore')::int), 0) into v_done, v_ddone
    from public.refunds r, jsonb_array_elements(r.lines) x
    where r.original_sale_id = p_sale and (x ->> 'line_no')::int = v_line.line_no;
    if v_qty is null or v_qty < 1 or v_qty > v_line.qty - v_done then
      raise exception 'only % of that item can still be refunded', v_line.qty - v_done;
    end if;
    -- A sold gift card goes back only while nobody has paid with it; it is then switched off.
    if v_line.line_type = 'giftcard' then
      select g.id into v_gc from public.gift_cards g where g.sold_sale_id = p_sale and g.sold_line_no = v_line.line_no for update;
      if exists (select 1 from public.gift_card_moves mv where mv.card_id = v_gc.id and mv.kind = 'redeem') then
        raise exception 'that gift card has already been used, so it can''t be refunded';
      end if;
      v_gc_lines := v_gc_lines || v_line.line_no;
    end if;
    -- This line's share of the discounts goes back with it: counted on everything refunded so far, so the
    -- refunds of a line always add up to exactly what was paid for it.
    v_share := v_share || jsonb_build_object(v_line.line_no::text,
      round(v_line.discount_ore * (v_done + v_qty)::numeric / v_line.qty)::int - v_ddone);
  end loop;


  -- Approval: a manager or owner of this store, with their PIN. A wrong PIN is answered, not raised, so it still counts.
  if not exists (select 1 from public.staff st where st.id = p_manager and st.store_id = v_staff.store_id and st.active
                 and st.role in ('manager', 'owner')) then
    return jsonb_build_object('ok', false, 'reason', 'not_manager');
  end if;
  select * into v_mgr from public.verify_pin(p_manager, p_manager_pin);
  if not v_mgr.ok then return jsonb_build_object('ok', false, 'reason', v_mgr.reason); end if;

  -- Copy each chosen line with everything under it (extras, meal parts), at the original prices.
  for v_req in select * from jsonb_array_elements(p_lines) loop
    v_qty := (v_req ->> 'qty')::int;
    v_map := '{}'::jsonb;
    for d in
      with recursive t as (
        select l.* from public.sale_lines l where l.sale_id = p_sale and l.line_no = (v_req ->> 'line_no')::int
        union all
        select l.* from public.sale_lines l join t on l.sale_id = p_sale and l.parent_line_no = t.line_no
      ) select * from t order by line_no
    loop
      n := n + 1;
      v_map := v_map || jsonb_build_object(d.line_no::text, n);
      v_out := v_out || jsonb_build_object('line_no', n, 'parent_line_no', (v_map ->> d.parent_line_no::text)::int,
        'line_type', d.line_type, 'item_id', d.item_id, 'modifier_id', d.modifier_id, 'slot_name', d.slot_name, 'name', d.name,
        'qty', v_qty, 'unit_price_ore', d.unit_price_ore, 'line_total_ore', d.unit_price_ore * v_qty,
        'discount_ore', case when d.parent_line_no is null then (v_share ->> d.line_no::text)::int else 0 end,
        'cost_ore', case when d.cost_ore is null then null else round(d.cost_ore::numeric * v_qty / d.qty)::int end);
    end loop;
  end loop;

  select coalesce(sum((l ->> 'line_total_ore')::int - (l ->> 'discount_ore')::int), 0) into v_total from jsonb_array_elements(v_out) l;
  if v_total <= 0 and p_method = 'card' then raise exception 'there is no money to send back to the card'; end if;
  -- Gift card value bought is not food: no moms on it, and it never goes back onto a gift card.
  select coalesce(sum((l ->> 'line_total_ore')::int), 0) into v_food from jsonb_array_elements(v_out) l where l ->> 'line_type' = 'giftcard';
  v_food := v_total - v_food;
  v_vat := round(v_food * v_orig.vat_rate / (100 + v_orig.vat_rate));
  -- Food money goes back onto the gift cards that paid for it first, newest first, each up to what it paid and
  -- has not had back yet. Only the rest goes back by p_method.
  v_rest := v_total;
  for m in select mv.card_id, -mv.amount_ore as paid, g.code_last4 from public.gift_card_moves mv join public.gift_cards g on g.id = mv.card_id
           where mv.sale_id = p_sale and mv.kind = 'redeem' order by mv.seq desc loop
    exit when v_food <= 0;
    select m.paid - coalesce(sum(p.amount_ore), 0) into v_left from public.payments p join public.sales s on s.id = p.sale_id
    where s.refers_to = p_sale and s.kind = 'refund' and p.method = 'giftcard' and p.external_ref = m.card_id::text;
    v_take := least(v_left, v_food);
    continue when v_take <= 0;
    v_back := v_back || jsonb_build_object('card_id', m.card_id, 'last4', m.code_last4, 'amount_ore', v_take);
    v_food := v_food - v_take;
    v_rest := v_rest - v_take;
  end loop;

  if p_method = 'card' and v_rest > 0 then
    select c.sumup_transaction_id, c.transaction_code, c.amount_ore into v_card from public.card_attempts c
    where c.sale_id = p_sale and c.status = 'successful';
    if not found or v_card.sumup_transaction_id is null then
      raise exception 'this order was not paid by card through the till, so the money can''t go back to a card; choose cash';
    end if;
    v_ext := v_card.transaction_code;
    select v_card.amount_ore - coalesce(sum(p.amount_ore), 0) into v_card_left
    from public.payments p join public.sales s on s.id = p.sale_id
    where s.refers_to = p_sale and s.kind = 'refund' and p.method = 'card';
    if v_rest > v_card_left then raise exception 'that is more than is left on the card payment'; end if;
  end if;

  v_day := private.business_day_at(v_staff.store_id, now());
  insert into public.order_counters (store_id, business_day, last_no) values (v_staff.store_id, v_day, 1)
  on conflict (store_id, business_day) do update set last_no = public.order_counters.last_no + 1
  returning last_no into v_no;

  insert into public.sales (store_id, business_day, order_no, kind, refers_to, staff_id, user_id, dine, total_ore, vat_rate, vat_ore)
  values (v_staff.store_id, v_day, v_no, 'refund', p_sale, v_staff.staff_id, auth.uid(), v_orig.dine, v_total, v_orig.vat_rate, v_vat)
  returning id into v_refund;
  insert into public.sale_lines (sale_id, store_id, line_no, parent_line_no, line_type, item_id, modifier_id, slot_name, name, qty,
    unit_price_ore, line_total_ore, discount_ore, cost_ore)
  select v_refund, v_staff.store_id, r.line_no, r.parent_line_no, r.line_type, r.item_id, r.modifier_id, r.slot_name, r.name, r.qty,
    r.unit_price_ore, r.line_total_ore, r.discount_ore, r.cost_ore
  from jsonb_to_recordset(v_out) as r(line_no int, parent_line_no int, line_type text, item_id uuid, modifier_id uuid,
    slot_name text, name text, qty int, unit_price_ore int, line_total_ore int, discount_ore int, cost_ore int);
  insert into public.payments (sale_id, store_id, method, amount_ore, external_ref)
  select v_refund, v_staff.store_id, 'giftcard', (g ->> 'amount_ore')::int, g ->> 'card_id' from jsonb_array_elements(v_back) g;
  insert into public.gift_card_moves (card_id, store_id, sale_id, amount_ore, kind)
  select (g ->> 'card_id')::uuid, v_staff.store_id, v_refund, (g ->> 'amount_ore')::int, 'refund' from jsonb_array_elements(v_back) g;
  if v_rest > 0 or jsonb_array_length(v_back) = 0 then
    insert into public.payments (sale_id, store_id, method, amount_ore, external_ref)
    values (v_refund, v_staff.store_id, p_method, v_rest, v_ext);
    v_back := v_back || jsonb_build_object('method', p_method, 'amount_ore', v_rest);
  end if;
  -- Sold gift cards that came back: what is on them is taken off, and they are switched off.
  for v_gc in select g.id from public.gift_cards g where g.sold_sale_id = p_sale and g.sold_line_no = any(v_gc_lines) loop
    v_left := private.gift_card_balance(v_gc.id);
    if v_left <> 0 then
      insert into public.gift_card_moves (card_id, store_id, sale_id, amount_ore, kind) values (v_gc.id, v_staff.store_id, v_refund, -v_left, 'void');
    end if;
    update public.gift_cards set active = false where id = v_gc.id;
  end loop;
  perform private.finish_sale(v_refund, 'paid');
  insert into public.refunds (sale_id, original_sale_id, store_id, reason, approved_by, lines)
  select v_refund, p_sale, v_staff.store_id, p_reason, p_manager,
         jsonb_agg(jsonb_build_object('line_no', (x ->> 'line_no')::int, 'qty', (x ->> 'qty')::int,
           'discount_ore', (v_share ->> (x ->> 'line_no'))::int)) from jsonb_array_elements(p_lines) x;
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'refund', 'sale', v_refund::text,
    jsonb_build_object('order_no', v_no, 'original_order_no', v_orig.order_no, 'original_business_day', v_orig.business_day,
      'total_ore', v_total, 'method', p_method, 'to_gift_cards_ore', v_total - v_rest, 'approved_by', p_manager, 'reason', p_reason));

  -- Last step, so that if SumUp says no, nothing above is kept.
  if p_method = 'card' and v_rest > 0 then
    if v_card.sumup_transaction_id !~ '^[A-Za-z0-9-]{1,64}$' then raise exception 'unexpected SumUp payment id'; end if;
    select * into v_res from private.sumup('POST', '/v0.1/me/refund/' || v_card.sumup_transaction_id,
      jsonb_build_object('amount', round(v_rest / 100.0, 2)));
    if v_res.status not between 200 and 299 then
      raise exception 'SumUp did not make the card refund, so nothing was recorded: %', private.sumup_reason(v_res.status, v_res.body);
    end if;
  end if;

  return jsonb_build_object('ok', true, 'refund_id', v_refund, 'order_no', v_no, 'total_ore', v_total, 'back', v_back);
end $$;

-- ===== 6. Food cost report (managers and the owner, back office unlocked) =====
create function public.cost_report(p_store uuid, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_from is null or p_to is null then raise exception 'choose a start and an end date'; end if;
  if p_to < p_from then raise exception 'the end date is before the start date'; end if;
  if p_to - p_from > 365 then raise exception 'choose at most one year'; end if;
  return (
    with paid as (
      select x.id, x.business_day, case when x.kind = 'refund' then -1 else 1 end as sign,
        x.total_ore - x.vat_ore - coalesce((select sum(l.line_total_ore) from public.sale_lines l
                                            where l.sale_id = x.id and l.line_type = 'giftcard'), 0)::int as net_ex
      from public.sales x
      where x.store_id = p_store and x.status = 'paid' and x.business_day between p_from and p_to
    ), lines as (
      select p.business_day, p.sign, l.* from paid p join public.sale_lines l on l.sale_id = p.id
    ), tops as (  -- items and meal choices with the cost of their extras
      select t.name, t.sign, t.qty, t.cost_ore is null as missing,
        coalesce(t.cost_ore, 0) + coalesce((select sum(e.cost_ore) from lines e where e.sale_id = t.sale_id
                                              and e.parent_line_no = t.line_no and e.line_type = 'extra'), 0) as cost
      from lines t where t.line_type in ('item','choice')
    )
    select jsonb_build_object(
      'from', p_from, 'to', p_to,
      'net_ex_vat_ore', (select coalesce(sum(sign * net_ex), 0) from paid),
      'cost_ore', (select coalesce(sum(sign * cost_ore), 0) from lines where cost_ore is not null),
      'gross_profit_ore', (select coalesce(sum(sign * net_ex), 0) from paid)
                          - (select coalesce(sum(sign * cost_ore), 0) from lines where cost_ore is not null),
      'missing_lines', greatest(0, (select coalesce(sum(sign), 0) from lines where line_type in ('item','choice') and cost_ore is null)),
      'days', (select coalesce(jsonb_agg(jsonb_build_object('business_day', d.business_day, 'net_ex_vat_ore', d.net_ex,
                  'cost_ore', d.cost) order by d.business_day), '[]'::jsonb)
               from (select p.business_day, sum(p.sign * p.net_ex) as net_ex,
                       coalesce((select sum(l.sign * l.cost_ore) from lines l where l.business_day = p.business_day and l.cost_ore is not null), 0) as cost
                     from paid p group by p.business_day) d),
      'items', (select coalesce(jsonb_agg(jsonb_build_object('name', i.name, 'qty', i.qty, 'cost_ore', i.cost, 'missing', i.missing)
                  order by i.cost desc, i.name), '[]'::jsonb)
                from (select name, sum(sign * qty) as qty, sum(sign * cost) as cost, bool_or(missing) as missing
                      from tops group by name having sum(sign * qty) <> 0 or sum(sign * cost) <> 0) i)
    ));
end $$;

revoke all on function private.ingredient_cost(uuid, text), private.with_costs(jsonb) from public, anon, authenticated;
revoke all on function public.cost_report(uuid, date, date), public.create_sale(text, text, jsonb, jsonb),
  public.create_refund(text, uuid, jsonb, text, text, uuid, text) from public, anon;
grant execute on function public.cost_report(uuid, date, date), public.create_sale(text, text, jsonb, jsonb),
  public.create_refund(text, uuid, jsonb, text, text, uuid, text) to authenticated;
