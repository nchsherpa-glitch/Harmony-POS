-- Roles, part 2: every rule checks a tick of the person's role instead of the fixed manager/owner words.
-- The back office actions below are the current definitions with only their access check changed.

-- ===== Checkers =====
-- The person is active and their role is Owner or has the tick.
create function private.staff_can(p_staff uuid, p_perm text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select st.active and (r.kind = 'owner' or p_perm = any(r.perms))
                   from public.staff st join public.roles r on r.id = st.role_id where st.id = p_staff), false);
$$;

-- May open the back office: Owner, or any back office tab ticked.
create function private.can_unlock(p_staff uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select st.active and (r.kind = 'owner' or r.perms && array['bo_menu','bo_ingredients','bo_discounts',
                     'bo_giftcards','bo_card','bo_reports','bo_history','bo_staff'])
                   from public.staff st join public.roles r on r.id = st.role_id where st.id = p_staff), false);
$$;

-- First-time setup: nobody yet who could manage staff with a code (an Owner or a role with the Staff tick).
create function private.first_setup(p_store uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select not exists (select 1 from public.staff st join public.roles r on r.id = st.role_id
                     where st.store_id = p_store and st.active and (r.kind = 'owner' or 'bo_staff' = any(r.perms)));
$$;

-- The staff member whose code opened the back office on this account (still within the 2 hours).
create function private.unlock_staff(p_store uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select b.staff_id from private.back_office_access b
  where b.store_id = p_store and b.user_id = auth.uid() and b.expires_at > now();
$$;

-- A back office action of one tab: an owner/manager account, opened by someone whose role has that tab's tick
-- (checked at every action, so a removed tick counts at once), or first-time setup.
create function private.can_manage(p_store uuid, p_perm text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.store_members sm
    where sm.store_id = p_store and sm.user_id = auth.uid() and sm.role in ('owner','manager'))
  and (private.staff_can(private.unlock_staff(p_store), p_perm) or private.first_setup(p_store));
$$;

-- The level of whoever opened the back office, while they still may.
create or replace function private.unlock_role(p_store uuid) returns text
language sql stable security definer set search_path = '' as $$
  select st.role from public.staff st
  where st.id = private.unlock_staff(p_store) and st.store_id = p_store and private.can_unlock(st.id);
$$;

-- The back office is open (any tab): used by owner-only actions before their owner check.
create or replace function private.is_store_admin(p_store uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.store_members sm
    where sm.store_id = p_store and sm.user_id = auth.uid() and sm.role in ('owner','manager'))
  and (private.unlock_role(p_store) is not null or private.first_setup(p_store));
$$;

-- Owner rights need the Owner's own code; a shop with no Owner on the staff list accepts the code of someone
-- who may open the back office (so the owner can still add themselves).
create or replace function private.is_store_owner(p_store uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.store_members sm
    where sm.store_id = p_store and sm.user_id = auth.uid() and sm.role = 'owner')
  and (private.unlock_role(p_store) = 'owner'
       or (private.unlock_role(p_store) is not null
           and not exists (select 1 from public.staff st join public.roles r on r.id = st.role_id
                           where st.store_id = p_store and st.active and r.kind = 'owner'))
       or private.first_setup(p_store));
$$;

revoke all on function private.staff_can(uuid, text), private.can_unlock(uuid), private.first_setup(uuid),
  private.unlock_staff(uuid), private.can_manage(uuid, text) from public, anon, authenticated;
-- Table policies run as the signed-in user, like is_store_admin before (it only answers about the caller).
grant execute on function private.can_manage(uuid, text) to authenticated;

-- ===== Table reads that were "back office open" =====
drop policy audit_select on public.audit_log;
create policy audit_select on public.audit_log for select to authenticated using (private.can_manage(store_id, 'bo_staff'));
drop policy members_select on public.store_members;
create policy members_select on public.store_members for select to authenticated using (user_id = auth.uid() or private.can_manage(store_id, 'bo_staff'));
drop policy ingredients_select on public.ingredients;
create policy ingredients_select on public.ingredients for select to authenticated
  using (private.can_manage(store_id, 'bo_ingredients') or private.can_manage(store_id, 'bo_menu'));
drop policy item_ingredients_select on public.item_ingredients;
create policy item_ingredients_select on public.item_ingredients for select to authenticated
  using (private.can_manage(store_id, 'bo_ingredients') or private.can_manage(store_id, 'bo_menu'));
drop policy modifier_ingredients_select on public.modifier_ingredients;
create policy modifier_ingredients_select on public.modifier_ingredients for select to authenticated
  using (private.can_manage(store_id, 'bo_ingredients') or private.can_manage(store_id, 'bo_menu'));

-- ===== Back office actions: each needs its tab's tick (bodies unchanged apart from that one check) =====
-- save_category: bo_menu
CREATE OR REPLACE FUNCTION public.save_category(p_store uuid, p_id uuid, p_name text, p_sort integer DEFAULT 0, p_active boolean DEFAULT true)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_id uuid;
begin
  if not private.can_manage(p_store, 'bo_menu') then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_id is null then
    insert into public.menu_categories (store_id, name, sort, active) values (p_store, trim(p_name), p_sort, p_active) returning id into v_id;
  else
    update public.menu_categories set name = trim(p_name), sort = p_sort, active = p_active
    where id = p_id and store_id = p_store returning id into v_id;
    if v_id is null then raise exception 'category not found'; end if;
  end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'category_saved', 'menu_category', v_id::text, jsonb_build_object('name', trim(p_name), 'active', p_active));
  return v_id;
end $function$;

-- save_item: bo_menu
CREATE OR REPLACE FUNCTION public.save_item(p_store uuid, p_id uuid, p_category uuid, p_name text, p_kind text, p_price_ore integer, p_active boolean, p_sort integer, p_groups uuid[], p_slots jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_id uuid; s jsonb; o jsonb; v_slot uuid; i int := 0; j int;
begin
  if not private.can_manage(p_store, 'bo_menu') then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_kind not in ('item','meal') then raise exception 'invalid kind'; end if;
  if not exists (select 1 from public.menu_categories c where c.id = p_category and c.store_id = p_store) then
    raise exception 'category not found';
  end if;
  if exists (select 1 from unnest(coalesce(p_groups, '{}')) g
             where not exists (select 1 from public.modifier_groups mg where mg.id = g and mg.store_id = p_store)) then
    raise exception 'extras group not found';
  end if;

  if p_id is null then
    insert into public.menu_items (store_id, category_id, name, kind, price_ore, sort, active)
    values (p_store, p_category, trim(p_name), p_kind, p_price_ore, p_sort, p_active) returning id into v_id;
  else
    update public.menu_items set category_id = p_category, name = trim(p_name), kind = p_kind, price_ore = p_price_ore,
      sort = p_sort, active = p_active
    where id = p_id and store_id = p_store returning id into v_id;
    if v_id is null then raise exception 'menu item not found'; end if;
  end if;

  delete from public.item_modifier_groups where item_id = v_id;
  insert into public.item_modifier_groups (store_id, item_id, group_id, sort)
  select p_store, v_id, g, ord from unnest(coalesce(p_groups, '{}')) with ordinality as u(g, ord);

  delete from public.meal_slots where meal_item_id = v_id;
  if p_kind = 'meal' then
    if p_slots is null or jsonb_array_length(p_slots) = 0 then raise exception 'a meal deal needs at least one choice step'; end if;
    for s in select * from jsonb_array_elements(p_slots) loop
      i := i + 1;
      if jsonb_array_length(coalesce(s->'options', '[]'::jsonb)) = 0 then
        raise exception 'each meal step needs at least one option';
      end if;
      insert into public.meal_slots (store_id, meal_item_id, name, sort) values (p_store, v_id, trim(s->>'name'), i) returning id into v_slot;
      j := 0;
      for o in select * from jsonb_array_elements(s->'options') loop
        j := j + 1;
        if not exists (select 1 from public.menu_items mi where mi.id = (o->>'item_id')::uuid and mi.store_id = p_store and mi.kind = 'item') then
          raise exception 'meal options must be normal menu items';
        end if;
        insert into public.meal_slot_options (store_id, slot_id, item_id, price_ore, sort)
        values (p_store, v_slot, (o->>'item_id')::uuid, coalesce((o->>'price_ore')::int, 0), j);
      end loop;
    end loop;
  end if;

  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'menu_item_saved', 'menu_item', v_id::text,
    jsonb_build_object('name', trim(p_name), 'kind', p_kind, 'price_ore', p_price_ore, 'active', p_active));
  return v_id;
end $function$;

-- save_modifier_group: bo_menu
CREATE OR REPLACE FUNCTION public.save_modifier_group(p_store uuid, p_id uuid, p_name text, p_max_select integer, p_modifiers jsonb, p_active boolean DEFAULT true)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_id uuid; m jsonb; v_mid uuid; v_keep uuid[] := '{}'; i int := 0;
begin
  if not private.can_manage(p_store, 'bo_menu') then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_id is null then
    insert into public.modifier_groups (store_id, name, max_select, active) values (p_store, trim(p_name), p_max_select, p_active) returning id into v_id;
  else
    update public.modifier_groups set name = trim(p_name), max_select = p_max_select, active = p_active
    where id = p_id and store_id = p_store returning id into v_id;
    if v_id is null then raise exception 'extras group not found'; end if;
  end if;
  for m in select * from jsonb_array_elements(coalesce(p_modifiers, '[]'::jsonb)) loop
    i := i + 1;
    v_mid := nullif(m->>'id', '')::uuid;
    if v_mid is null then
      insert into public.modifiers (store_id, group_id, name, price_ore, sort, active)
      values (p_store, v_id, trim(m->>'name'), (m->>'price_ore')::int, i, coalesce((m->>'active')::boolean, true))
      returning id into v_mid;
    else
      update public.modifiers set name = trim(m->>'name'), price_ore = (m->>'price_ore')::int, sort = i,
        active = coalesce((m->>'active')::boolean, true)
      where id = v_mid and group_id = v_id;
      if not found then raise exception 'extra not found'; end if;
    end if;
    v_keep := v_keep || v_mid;
  end loop;
  update public.modifiers set active = false where group_id = v_id and not (id = any(v_keep));
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'extras_saved', 'modifier_group', v_id::text, jsonb_build_object('name', trim(p_name), 'extras', jsonb_array_length(coalesce(p_modifiers,'[]'::jsonb))));
  return v_id;
end $function$;

-- set_item_active: bo_menu
CREATE OR REPLACE FUNCTION public.set_item_active(p_store uuid, p_item uuid, p_active boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not private.can_manage(p_store, 'bo_menu') then raise exception 'not allowed' using errcode = '42501'; end if;
  update public.menu_items set active = p_active where id = p_item and store_id = p_store;
  if not found then raise exception 'menu item not found'; end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, case when p_active then 'item_available' else 'item_sold_out' end, 'menu_item', p_item::text, '{}');
end $function$;

-- set_item_ingredients: bo_menu
CREATE OR REPLACE FUNCTION public.set_item_ingredients(p_store uuid, p_item uuid, p_text text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_text text := btrim(coalesce(p_text, ''));
begin
  if not private.can_manage(p_store, 'bo_menu') then raise exception 'not allowed' using errcode = '42501'; end if;
  if char_length(v_text) > 300 then raise exception 'ingredients can be at most 300 letters'; end if;
  update public.menu_items set ingredients = v_text where id = p_item and store_id = p_store;
  if not found then raise exception 'menu item not found'; end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'item_ingredients', 'menu_item', p_item::text, jsonb_build_object('ingredients', v_text));
end $function$;

-- set_category_colour: bo_menu
CREATE OR REPLACE FUNCTION public.set_category_colour(p_store uuid, p_category uuid, p_colour text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v text;
begin
  if not private.can_manage(p_store, 'bo_menu') then raise exception 'not allowed' using errcode = '42501'; end if;
  v := private.menu_colour(p_colour);
  update public.menu_categories set colour = v where id = p_category and store_id = p_store;
  if not found then raise exception 'category not found'; end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'category_colour', 'menu_category', p_category::text, jsonb_build_object('colour', v));
end $function$;

-- set_item_colour: bo_menu
CREATE OR REPLACE FUNCTION public.set_item_colour(p_store uuid, p_item uuid, p_colour text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v text;
begin
  if not private.can_manage(p_store, 'bo_menu') then raise exception 'not allowed' using errcode = '42501'; end if;
  v := private.menu_colour(p_colour);
  update public.menu_items set colour = v where id = p_item and store_id = p_store;
  if not found then raise exception 'menu item not found'; end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'item_colour', 'menu_item', p_item::text, jsonb_build_object('colour', v));
end $function$;

-- save_ingredient: bo_ingredients
CREATE OR REPLACE FUNCTION public.save_ingredient(p_store uuid, p_id uuid, p_name text, p_unit text, p_pack_qty numeric, p_pack_price_ore integer, p_active boolean)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_name text := btrim(coalesce(p_name, '')); v_id uuid; v_item uuid;
begin
  if not private.can_manage(p_store, 'bo_ingredients') then raise exception 'not allowed' using errcode = '42501'; end if;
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
end $function$;

-- delete_ingredient: bo_ingredients
CREATE OR REPLACE FUNCTION public.delete_ingredient(p_store uuid, p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not private.can_manage(p_store, 'bo_ingredients') then raise exception 'not allowed' using errcode = '42501'; end if;
  if exists (select 1 from public.item_ingredients l where l.ingredient_id = p_id)
     or exists (select 1 from public.modifier_ingredients l where l.ingredient_id = p_id) then
    raise exception 'that ingredient is used in a recipe; switch it off instead';
  end if;
  delete from public.ingredients where id = p_id and store_id = p_store;
  if not found then raise exception 'ingredient not found'; end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'ingredient_deleted', 'ingredient', p_id::text, '{}'::jsonb);
end $function$;

-- set_item_recipe: bo_ingredients
CREATE OR REPLACE FUNCTION public.set_item_recipe(p_store uuid, p_item uuid, p_lines jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_kind text;
begin
  if not private.can_manage(p_store, 'bo_ingredients') then raise exception 'not allowed' using errcode = '42501'; end if;
  select mi.kind into v_kind from public.menu_items mi where mi.id = p_item and mi.store_id = p_store;
  if v_kind is null then raise exception 'menu item not found'; end if;
  if v_kind = 'meal' and jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) > 0 then raise exception 'meal deals have no recipe of their own'; end if;
  delete from public.item_ingredients where item_id = p_item;
  insert into public.item_ingredients (store_id, item_id, ingredient_id, qty, sort)
  select p_store, p_item, r.ingredient_id, r.qty, r.sort from private.recipe_lines(p_store, coalesce(p_lines, '[]'::jsonb)) r;
  perform private.refresh_recipe_text(p_item);
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'item_recipe', 'menu_item', p_item::text, jsonb_build_object('lines', coalesce(p_lines, '[]'::jsonb)));
end $function$;

-- set_modifier_recipe: bo_ingredients
CREATE OR REPLACE FUNCTION public.set_modifier_recipe(p_store uuid, p_modifier uuid, p_lines jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not private.can_manage(p_store, 'bo_ingredients') then raise exception 'not allowed' using errcode = '42501'; end if;
  if not exists (select 1 from public.modifiers md where md.id = p_modifier and md.store_id = p_store) then raise exception 'extra not found'; end if;
  delete from public.modifier_ingredients where modifier_id = p_modifier;
  insert into public.modifier_ingredients (store_id, modifier_id, ingredient_id, qty, sort)
  select p_store, p_modifier, r.ingredient_id, r.qty, r.sort from private.recipe_lines(p_store, coalesce(p_lines, '[]'::jsonb)) r;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'modifier_recipe', 'modifier', p_modifier::text, jsonb_build_object('lines', coalesce(p_lines, '[]'::jsonb)));
end $function$;

-- save_discount: bo_discounts
CREATE OR REPLACE FUNCTION public.save_discount(p_store uuid, p_id uuid, p_name text, p_kind text, p_value integer, p_applies text, p_active boolean)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_id uuid; v_name text;
begin
  if not private.can_manage(p_store, 'bo_discounts') then raise exception 'not allowed' using errcode = '42501'; end if;
  v_name := private.check_discount_name(p_name);
  perform private.check_discount_value(p_kind, p_value);
  if p_applies not in ('order','item') then raise exception 'choose whole order or one item'; end if;
  if p_id is null then
    insert into public.discounts (store_id, name, kind, value, applies, active)
    values (p_store, v_name, p_kind, p_value, p_applies, coalesce(p_active, true)) returning id into v_id;
  else
    update public.discounts d set name = v_name, kind = p_kind, value = p_value, applies = p_applies, active = coalesce(p_active, true)
    where d.id = p_id and d.store_id = p_store returning d.id into v_id;
    if v_id is null then raise exception 'discount not found'; end if;
  end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'discount_saved', 'discount', v_id::text,
          jsonb_build_object('name', v_name, 'kind', p_kind, 'value', p_value, 'applies', p_applies, 'active', coalesce(p_active, true)));
  return v_id;
end $function$;

-- save_voucher: bo_discounts
CREATE OR REPLACE FUNCTION public.save_voucher(p_store uuid, p_id uuid, p_name text, p_kind text, p_value integer, p_max_uses integer, p_valid_until date, p_active boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id uuid; v_name text; v_code text; v_raw text; v_old public.vouchers;
  v_abc constant text := '23456789ABCDEFGHJKMNPQRSTUVWXYZ'; b bytea; i int;
begin
  if not private.can_manage(p_store, 'bo_discounts') then raise exception 'not allowed' using errcode = '42501'; end if;
  v_name := private.check_discount_name(p_name);
  perform private.check_discount_value(p_kind, p_value);
  if p_max_uses is not null and p_max_uses < 1 then raise exception 'uses allowed must be 1 or more, or no limit'; end if;
  if p_valid_until is null then raise exception 'choose the last day the voucher can be used'; end if;
  if p_id is null then
    loop
      b := extensions.gen_random_bytes(8); v_raw := '';
      for i in 0..7 loop v_raw := v_raw || substr(v_abc, 1 + get_byte(b, i) % 31, 1); end loop;
      exit when not exists (select 1 from private.voucher_codes c where c.store_id = p_store
                            and c.lookup = private.code_fingerprint(p_store, 'voucher:' || v_raw));
    end loop;
    v_code := 'HV-' || substr(v_raw, 1, 4) || '-' || substr(v_raw, 5, 4);
    insert into public.vouchers (store_id, name, kind, value, max_uses, valid_until, active, code_last4, created_by)
    values (p_store, v_name, p_kind, p_value, p_max_uses, p_valid_until, coalesce(p_active, true), right(v_raw, 4),
            (select a.staff_id from private.back_office_access a where a.store_id = p_store and a.user_id = auth.uid()))
    returning id into v_id;
    insert into private.voucher_codes (voucher_id, store_id, code, lookup)
    values (v_id, p_store, v_code, private.code_fingerprint(p_store, 'voucher:' || v_raw));
  else
    select * into v_old from public.vouchers v where v.id = p_id and v.store_id = p_store for update;
    if not found then raise exception 'voucher not found'; end if;
    if v_old.kind <> p_kind or v_old.value <> p_value then raise exception 'make a new voucher to change its value'; end if;
    update public.vouchers v set name = v_name, max_uses = p_max_uses, valid_until = p_valid_until, active = coalesce(p_active, true)
    where v.id = p_id;
    v_id := p_id;
  end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'voucher_saved', 'voucher', v_id::text, jsonb_build_object('name', v_name, 'kind', p_kind, 'value', p_value,
          'max_uses', p_max_uses, 'valid_until', p_valid_until, 'active', coalesce(p_active, true), 'new', p_id is null));
  return jsonb_build_object('id', v_id, 'code', v_code);
end $function$;

-- list_vouchers: bo_discounts
CREATE OR REPLACE FUNCTION public.list_vouchers(p_store uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not private.can_manage(p_store, 'bo_discounts') then raise exception 'not allowed' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name, 'kind', v.kind, 'value', v.value,
            'max_uses', v.max_uses, 'uses', private.voucher_uses(v.id), 'valid_until', v.valid_until, 'active', v.active,
            'code_last4', v.code_last4) order by v.created_at desc), '[]'::jsonb)
          from public.vouchers v where v.store_id = p_store);
end $function$;

-- voucher_code: bo_discounts
CREATE OR REPLACE FUNCTION public.voucher_code(p_store uuid, p_voucher uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_code text;
begin
  if not private.can_manage(p_store, 'bo_discounts') then raise exception 'not allowed' using errcode = '42501'; end if;
  select c.code into v_code from private.voucher_codes c where c.voucher_id = p_voucher and c.store_id = p_store;
  if v_code is null then raise exception 'voucher not found'; end if;
  insert into public.audit_log (store_id, action, entity, entity_id) values (p_store, 'voucher_code_shown', 'voucher', p_voucher::text);
  return v_code;
end $function$;

-- find_gift_card_admin: bo_giftcards
CREATE OR REPLACE FUNCTION public.find_gift_card_admin(p_store uuid, p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.gift_cards;
begin
  if not private.can_manage(p_store, 'bo_giftcards') then raise exception 'not allowed' using errcode = '42501'; end if;
  c := private.find_gift_card(p_store, p_code);
  if c.id is null then return null; end if;
  return jsonb_build_object('card_id', c.id, 'last4', c.code_last4, 'value_ore', c.value_ore, 'balance_ore', private.gift_card_balance(c.id),
    'valid_until', c.valid_until, 'active', c.active, 'problem', private.gift_card_problem(c),
    'moves', (select coalesce(jsonb_agg(jsonb_build_object('kind', m.kind, 'amount_ore', m.amount_ore, 'sale_id', m.sale_id,
                'order_no', s.order_no, 'business_day', s.business_day, 'created_at', m.created_at) order by m.seq), '[]'::jsonb)
              from public.gift_card_moves m left join public.sales s on s.id = m.sale_id where m.card_id = c.id));
end $function$;

-- set_gift_card: bo_giftcards
CREATE OR REPLACE FUNCTION public.set_gift_card(p_store uuid, p_card uuid, p_active boolean, p_valid_until date)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.gift_cards; v_day date;
begin
  if not private.can_manage(p_store, 'bo_giftcards') then raise exception 'not allowed' using errcode = '42501'; end if;
  select * into c from public.gift_cards g where g.id = p_card and g.store_id = p_store for update;
  if not found then raise exception 'gift card not found'; end if;
  if p_valid_until is not null and p_valid_until <> c.valid_until then
    v_day := private.business_day_at(p_store, now());
    if p_valid_until < v_day or p_valid_until > v_day + interval '10 years' then
      raise exception 'choose a valid-until date from today up to 10 years ahead';
    end if;
    insert into public.gift_card_moves (card_id, store_id, amount_ore, kind) values (c.id, p_store, 0, 'extend');
  end if;
  update public.gift_cards g set active = coalesce(p_active, c.active), valid_until = coalesce(p_valid_until, c.valid_until) where g.id = c.id;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'gift_card_changed', 'gift_card', c.id::text, jsonb_build_object('active', coalesce(p_active, c.active),
    'valid_until', coalesce(p_valid_until, c.valid_until), 'was_active', c.active, 'was_valid_until', c.valid_until));
end $function$;

-- card_pair_reader: bo_card
CREATE OR REPLACE FUNCTION public.card_pair_reader(p_store uuid, p_code text, p_name text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_res record; v_sumup_id text; v_id uuid;
begin
  if not private.can_manage(p_store, 'bo_card') then raise exception 'not allowed'; end if;
  p_code := upper(trim(coalesce(p_code, '')));
  p_name := trim(coalesce(p_name, ''));
  if p_code !~ '^[A-Z0-9]{4,16}$' then raise exception 'the pairing code is the letters and numbers shown on the reader'; end if;
  if length(p_name) not between 1 and 40 then raise exception 'give the reader a name (up to 40 characters)'; end if;
  select * into v_res from private.sumup('POST', '/v0.1/merchants/{mc}/readers', jsonb_build_object('pairing_code', p_code, 'name', p_name));
  if v_res.status not between 200 and 299 then
    raise exception 'SumUp did not accept the pairing code: %', private.sumup_reason(v_res.status, v_res.body);
  end if;
  v_sumup_id := v_res.body ->> 'id';
  if v_sumup_id is null or v_sumup_id !~ '^[A-Za-z0-9_-]{1,64}$' then raise exception 'SumUp sent back an unexpected reader id'; end if;
  update public.card_readers set active = false where store_id = p_store and active;
  insert into public.card_readers (store_id, sumup_reader_id, name) values (p_store, v_sumup_id, p_name) returning id into v_id;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'card_reader_paired', 'card_reader', v_id::text, jsonb_build_object('name', p_name));
  return v_id;
end $function$;

-- card_remove_reader: bo_card
CREATE OR REPLACE FUNCTION public.card_remove_reader(p_store uuid, p_reader uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not private.can_manage(p_store, 'bo_card') then raise exception 'not allowed'; end if;
  update public.card_readers set active = false where id = p_reader and store_id = p_store and active;
  if not found then raise exception 'reader not found'; end if;
  insert into public.audit_log (store_id, action, entity, entity_id) values (p_store, 'card_reader_removed', 'card_reader', p_reader::text);
end $function$;

-- cost_report: bo_reports
CREATE OR REPLACE FUNCTION public.cost_report(p_store uuid, p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not private.can_manage(p_store, 'bo_reports') then raise exception 'not allowed' using errcode = '42501'; end if;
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
end $function$;

-- order_history: bo_history
CREATE OR REPLACE FUNCTION public.order_history(p_store uuid, p_from date, p_to date, p_filters jsonb, p_page integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare f jsonb := coalesce(p_filters, '{}'::jsonb); v_out jsonb;
begin
  if not private.can_manage(p_store, 'bo_history') then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_from is null or p_to is null then raise exception 'choose a start and an end date'; end if;
  if p_to < p_from then raise exception 'the end date is before the start date'; end if;
  if p_to - p_from > 365 then raise exception 'choose at most one year'; end if;
  if jsonb_typeof(f) <> 'object' then raise exception 'filters must be a set of choices'; end if;
  if f->>'method' is not null and f->>'method' not in ('cash','card','giftcard') then raise exception 'unknown payment method'; end if;
  if f->>'dine' is not null and f->>'dine' not in ('eat_in','takeaway') then raise exception 'choose eat in or takeaway'; end if;
  if f->>'kind' is not null and f->>'kind' not in ('sale','refund') then raise exception 'choose sales or refunds'; end if;
  if p_page is not null and p_page < 0 then raise exception 'unknown page'; end if;

  with h as materialized (
    select x.id, x.business_day, x.order_no, x.finished_at, x.kind, x.refers_to, x.staff_id,
      case when x.kind = 'refund' then -1 else 1 end as sign, x.total_ore,
      x.total_ore - x.vat_ore - coalesce((select sum(l.line_total_ore) from public.sale_lines l
                                          where l.sale_id = x.id and l.line_type = 'giftcard'), 0)::int as net_ex,
      coalesce((select sum(l.cost_ore) from public.sale_lines l where l.sale_id = x.id and l.cost_ore is not null), 0)::int as cost,
      (select count(*) from public.sale_lines l where l.sale_id = x.id and l.line_type in ('item','choice') and l.cost_ore is null)::int as missing
    from public.sales x
    where x.store_id = p_store and x.status = 'paid' and x.business_day between p_from and p_to
      and (f->>'staff_id' is null or x.staff_id = (f->>'staff_id')::uuid)
      and (f->>'dine' is null or x.dine = f->>'dine')
      and (f->>'kind' is null or x.kind = f->>'kind')
      and (f->>'order_no' is null or x.order_no = (f->>'order_no')::int)
      and (f->>'method' is null or exists (select 1 from public.payments p where p.sale_id = x.id and p.method = f->>'method'))
  ), page as (
    select * from h order by finished_at desc, order_no desc
    offset coalesce(p_page, 0) * 50 limit case when p_page is null then null else 50 end
  )
  select jsonb_build_object(
    'totals', (select jsonb_build_object('orders', count(*), 'net_ex_vat_ore', coalesce(sum(sign * net_ex), 0),
        'cost_ore', coalesce(sum(sign * cost), 0), 'profit_ore', coalesce(sum(sign * (net_ex - cost)), 0),
        'missing_lines', greatest(0, coalesce(sum(sign * missing), 0))) from h),
    'has_more', p_page is not null and (select count(*) from h) > (p_page + 1) * 50,
    'rows', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'business_day', g.business_day, 'order_no', g.order_no,
        'finished_at', g.finished_at, 'kind', g.kind, 'refers_to', g.refers_to,
        'original_order_no', o.order_no, 'original_business_day', o.business_day,
        'staff_name', st.display_name,
        'summary', (select case when char_length(z.t) > 80 then left(z.t, 79) || '…' else z.t end from (
            select string_agg(case when l.qty > 1 then l.qty || '× ' || l.name else l.name end, ', ' order by l.line_no) as t
            from public.sale_lines l where l.sale_id = g.id and l.parent_line_no is null) z),
        'total_ore', g.sign * g.total_ore, 'net_ex_vat_ore', g.sign * g.net_ex, 'cost_ore', g.sign * g.cost,
        'profit_ore', g.sign * (g.net_ex - g.cost), 'missing', g.missing)
      order by g.finished_at desc, g.order_no desc), '[]'::jsonb)
      from page g left join public.sales o on o.id = g.refers_to left join public.staff st on st.id = g.staff_id))
  into v_out;
  if p_page is null and (v_out #>> '{totals,orders}')::int > 10000 then raise exception 'too many orders to download; choose fewer days'; end if;
  return v_out;
end $function$;

-- order_costs: bo_history
CREATE OR REPLACE FUNCTION public.order_costs(p_store uuid, p_sale uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not private.can_manage(p_store, 'bo_history') then raise exception 'not allowed' using errcode = '42501'; end if;
  if not exists (select 1 from public.sales x where x.id = p_sale and x.store_id = p_store) then raise exception 'order not found'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'cost_ore', l.cost_ore) order by l.line_no), '[]'::jsonb)
    from public.sale_lines l where l.sale_id = p_sale);
end $function$;

-- upsert_staff: bo_staff
CREATE OR REPLACE FUNCTION public.upsert_staff(p_store uuid, p_staff uuid, p_name text, p_role_id uuid, p_pin text DEFAULT NULL::text, p_active boolean DEFAULT true)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id uuid;
  v_owner boolean;
  v_existing_role text;
  v_role record;
begin
  if not private.can_manage(p_store, 'bo_staff') then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  select r.id, r.name, r.kind into v_role from public.roles r where r.id = p_role_id and r.store_id = p_store;
  if not found then
    raise exception 'role not found';
  end if;
  if p_pin is not null and p_pin !~ '^[0-9]{6}$' then
    raise exception 'a code is 6 numbers';
  end if;
  v_owner := private.is_store_owner(p_store);
  if p_pin is not null then
    if private.till_paused(p_store) then raise exception 'too many wrong codes; wait a moment and try again'; end if;
    if p_active and private.code_taken(p_store, p_staff, p_pin) then
      perform private.code_failed(p_store);
      return null;  -- the app says "that code is already taken"; nothing was changed
    end if;
  end if;
  if v_role.kind = 'owner' and not v_owner then
    raise exception 'only the owner can assign the owner role' using errcode = '42501';
  end if;

  if p_staff is null then
    if p_pin is null then
      raise exception 'a code is required for new staff';
    end if;
    insert into public.staff (store_id, display_name, role, role_id, active)
    values (p_store, trim(p_name), 'cashier', p_role_id, p_active)
    returning id into v_id;
    if p_active then perform private.set_code(p_store, v_id, p_pin);
    else update public.staff set pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf')) where id = v_id; end if;
    insert into public.audit_log (store_id, action, entity, entity_id, details)
    values (p_store, 'staff_created', 'staff', v_id::text, jsonb_build_object('name', trim(p_name), 'role', v_role.name));
  else
    select st.role into v_existing_role from public.staff st where st.id = p_staff and st.store_id = p_store;
    if not found then
      raise exception 'staff member not found';
    end if;
    if v_existing_role = 'owner' and not v_owner then
      raise exception 'only the owner can change an owner' using errcode = '42501';
    end if;
    update public.staff st set display_name = trim(p_name), role_id = p_role_id, active = p_active
    where st.id = p_staff;
    if p_pin is not null and p_active then perform private.set_code(p_store, p_staff, p_pin); end if;
    -- An inactive person's code is freed for someone else.
    if not p_active then update public.staff st set code_lookup = null where st.id = p_staff; end if;
    v_id := p_staff;
    insert into public.audit_log (store_id, action, entity, entity_id, details)
    values (p_store, 'staff_updated', 'staff', v_id::text,
      jsonb_build_object('name', trim(p_name), 'role', v_role.name, 'active', p_active, 'pin_changed', p_pin is not null and p_active));
  end if;
  return v_id;
end;
$function$;

-- ===== Till rules: the person's ticks instead of their fixed role =====
-- kitchen_today
CREATE OR REPLACE FUNCTION public.kitchen_today(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_staff record; v_day date;
begin
  select * into v_staff from private.session_staff(p_token);
  if not private.staff_can(v_staff.staff_id, 'kitchen') then
    raise exception 'only a manager can use the kitchen screen' using errcode = '42501';
  end if;
  v_day := private.business_day_at(v_staff.store_id, now());
  return jsonb_build_object('business_day', v_day, 'items', (
    select coalesce(jsonb_agg(jsonb_build_object('item_id', q.item_id, 'qty', q.qty) order by q.qty desc), '[]'::jsonb)
    from (select l.item_id, sum(case when s.kind = 'refund' then -l.qty else l.qty end)::int as qty
          from public.sales s join public.sale_lines l on l.sale_id = s.id
          where s.store_id = v_staff.store_id and s.business_day = v_day and s.status = 'paid'
            and l.line_type in ('item', 'choice') and l.item_id is not null
          group by l.item_id) q
    where q.qty > 0));
end $function$;

-- set_ticket_status
CREATE OR REPLACE FUNCTION public.set_ticket_status(p_token text, p_sale uuid, p_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_staff record; v_old text; v_no int;
begin
  select * into v_staff from private.session_staff(p_token);
  if not private.staff_can(v_staff.staff_id, 'kitchen') then
    raise exception 'only a manager can use the kitchen screen' using errcode = '42501';
  end if;
  if p_status is null or p_status not in ('new','done','collected') then
    raise exception 'unknown kitchen status';
  end if;
  select k.status, s.order_no into v_old, v_no
  from public.kitchen_tickets k join public.sales s on s.id = k.sale_id
  where k.sale_id = p_sale and k.store_id = v_staff.store_id for update of k;
  if not found then raise exception 'order not found'; end if;
  if v_old = p_status then return; end if;
  update public.kitchen_tickets set status = p_status, updated_at = now() where sale_id = p_sale;
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'kitchen_status', 'sale', p_sale::text,
    jsonb_build_object('order_no', v_no, 'from', v_old, 'to', p_status));
end $function$;

-- open_back_office
CREATE OR REPLACE FUNCTION public.open_back_office(p_token text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_staff record;
begin
  select * into v_staff from private.session_staff(p_token);
  if not private.can_unlock(v_staff.staff_id) then
    raise exception 'only a manager or the owner can open the back office' using errcode = '42501';
  end if;
  insert into private.back_office_access (store_id, user_id, staff_id, role, expires_at)
  values (v_staff.store_id, auth.uid(), v_staff.staff_id, v_staff.role, now() + interval '2 hours')
  on conflict (store_id, user_id) do update
    set staff_id = excluded.staff_id, role = excluded.role, expires_at = excluded.expires_at;
  insert into public.audit_log (store_id, staff_id, action, entity)
  values (v_staff.store_id, v_staff.staff_id, 'back_office_opened', 'back_office');
end $function$;

-- close_day: the approver needs the Approve tick
CREATE OR REPLACE FUNCTION public.close_day(p_token text, p_counted_ore integer, p_to_bank_ore integer, p_reason text, p_manager uuid, p_manager_pin text, p_starting_ore integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_staff record; v_p record; v_rep jsonb; v_mgr record; v_first boolean; v_open int; v_expected int; v_diff int;
  v_start timestamptz; v_now timestamptz := now(); v_id uuid; v_no int; v_z public.z_reports;
begin
  select * into v_staff from private.session_staff(p_token);
  perform 1 from public.stores st where st.id = v_staff.store_id for update;  -- same lock as finishing a sale: nothing slips between
  if exists (select 1 from public.sales s where s.store_id = v_staff.store_id and s.status = 'pending') then
    raise exception 'finish or cancel the open orders first';
  end if;
  select * into v_p from private.open_period(v_staff.store_id);
  v_first := (v_p.last_z).id is null;
  if v_first and p_starting_ore is null then raise exception 'enter the starting cash (what was in the drawer when the till started)'; end if;
  if p_counted_ore is null or p_to_bank_ore is null
     or p_counted_ore not between 0 and 100000000 or p_to_bank_ore not between 0 and 100000000
     or (v_first and p_starting_ore not between 0 and 100000000) then
    raise exception 'amounts must be between 0 and 1.000.000 kr.';
  end if;
  if p_to_bank_ore > p_counted_ore then raise exception 'more to the bank than is in the drawer'; end if;

  v_rep := private.period_report(v_staff.store_id, v_p.from_seq, v_p.to_seq);
  v_open := case when v_first then p_starting_ore else (v_p.last_z).next_opening_ore end;
  v_expected := v_open + (v_rep #>> '{methods,cash_in_ore}')::int - (v_rep #>> '{methods,cash_out_ore}')::int;
  v_diff := p_counted_ore - v_expected;
  p_reason := nullif(trim(coalesce(p_reason, '')), '');
  if v_diff <> 0 and coalesce(length(p_reason), 0) < 3 then
    raise exception 'write why the cash is %', case when v_diff < 0 then 'short' else 'over' end;
  end if;
  if length(p_reason) > 300 then raise exception 'the reason is too long'; end if;

  if not exists (select 1 from public.staff st where st.id = p_manager and st.store_id = v_staff.store_id
                 and private.staff_can(st.id, 'approve')) then
    return jsonb_build_object('ok', false, 'reason', 'not_manager');
  end if;
  select * into v_mgr from public.verify_pin(p_manager, p_manager_pin);
  if not v_mgr.ok then return jsonb_build_object('ok', false, 'reason', v_mgr.reason); end if;

  v_start := coalesce((v_p.last_z).period_end,
    (select min(s.created_at) from public.sales s where s.store_id = v_staff.store_id and s.chain_seq >= v_p.from_seq), v_now);
  v_no := coalesce((v_p.last_z).z_no, 0) + 1;
  v_z := row(gen_random_uuid(), v_staff.store_id, v_no, v_p.from_seq, v_p.to_seq, v_start, v_now, v_staff.staff_id, p_manager,
    v_open, v_expected, p_counted_ore, v_diff, p_reason, p_to_bank_ore, p_counted_ore - p_to_bank_ore,
    coalesce((v_p.last_z).grand_sales_ore, 0) + coalesce(v_rep #>> '{taken,sales_ore}', v_rep #>> '{sales,total_ore}')::bigint,
    coalesce((v_p.last_z).grand_refunds_ore, 0) + coalesce(v_rep #>> '{taken,refunds_ore}', v_rep #>> '{refunds,total_ore}')::bigint,
    v_rep, v_now, (v_p.last_z).hash, null)::public.z_reports;
  v_z.hash := private.z_hash(v_z);
  insert into public.z_reports select (v_z).*;
  v_id := v_z.id;

  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'z_report', 'z_report', v_id::text,
    jsonb_build_object('z_no', v_no, 'net_ore', v_rep -> 'net_ore', 'counted_ore', p_counted_ore, 'difference_ore', v_diff,
      'to_bank_ore', p_to_bank_ore, 'approved_by', p_manager, 'reason', p_reason));
  return jsonb_build_object('ok', true, 'z_id', v_id, 'z_no', v_no);
end $function$;

-- create_refund: approver needs the Approve tick; refund_self refunds without one
CREATE OR REPLACE FUNCTION public.create_refund(p_token text, p_sale uuid, p_lines jsonb, p_reason text, p_method text, p_manager uuid, p_manager_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  if p_manager is null and private.staff_can(v_staff.staff_id, 'refund_self') then
    p_manager := v_staff.staff_id;  -- refunds without a manager's PIN: the person approves their own refund
  else
    if not exists (select 1 from public.staff st where st.id = p_manager and st.store_id = v_staff.store_id
                   and private.staff_can(st.id, 'approve')) then
      return jsonb_build_object('ok', false, 'reason', 'not_manager');
    end if;
    select * into v_mgr from public.verify_pin(p_manager, p_manager_pin);
    if not v_mgr.ok then return jsonb_build_object('ok', false, 'reason', v_mgr.reason); end if;
  end if;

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
end $function$;

-- till_orders: today needs orders_today, other days orders_past
CREATE OR REPLACE FUNCTION public.till_orders(p_token text, p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_staff record;
begin
  select * into v_staff from private.session_staff(p_token);
  if p_day is null then raise exception 'choose a day'; end if;
  if p_day <> private.business_day_at(v_staff.store_id, now()) then
    if not private.staff_can(v_staff.staff_id, 'orders_past') then raise exception 'only a manager can look at earlier days'; end if;
  elsif not (private.staff_can(v_staff.staff_id, 'orders_today') or private.staff_can(v_staff.staff_id, 'orders_past')) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'order_no', x.order_no, 'business_day', x.business_day,
      'kind', x.kind, 'refers_to', x.refers_to, 'dine', x.dine, 'status', x.status, 'total_ore', x.total_ore,
      'created_at', x.created_at, 'finished_at', x.finished_at,
      'methods', (select coalesce(jsonb_agg(distinct p.method order by p.method), '[]'::jsonb) from public.payments p where p.sale_id = x.id))
    order by x.order_no desc), '[]'::jsonb)
    from public.sales x where x.store_id = v_staff.store_id and x.business_day = p_day);
end $function$;

