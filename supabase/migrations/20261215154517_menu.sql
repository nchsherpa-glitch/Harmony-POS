-- Step 2: Menu (categories, items, extras, meal deals).
-- Reads: store members. Writes: only through the admin-checked functions below.

create table public.menu_categories (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  name text not null check (length(trim(name)) between 1 and 40),
  sort int not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table public.menu_items (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  category_id uuid not null references public.menu_categories(id),
  name text not null check (length(trim(name)) between 1 and 60),
  kind text not null default 'item' check (kind in ('item','meal')),
  price_ore int not null check (price_ore between 0 and 10000000),
  sort int not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table public.modifier_groups (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  name text not null check (length(trim(name)) between 1 and 40),
  max_select int check (max_select is null or max_select >= 1),
  sort int not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table public.modifiers (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  group_id uuid not null references public.modifier_groups(id),
  name text not null check (length(trim(name)) between 1 and 40),
  price_ore int not null default 0 check (price_ore between 0 and 1000000),
  sort int not null default 0,
  active boolean not null default true
);

create table public.item_modifier_groups (
  store_id uuid not null references public.stores(id),
  item_id uuid not null references public.menu_items(id) on delete cascade,
  group_id uuid not null references public.modifier_groups(id),
  sort int not null default 0,
  primary key (item_id, group_id)
);

create table public.meal_slots (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  meal_item_id uuid not null references public.menu_items(id) on delete cascade,
  name text not null check (length(trim(name)) between 1 and 40),
  sort int not null default 0
);

create table public.meal_slot_options (
  store_id uuid not null references public.stores(id),
  slot_id uuid not null references public.meal_slots(id) on delete cascade,
  item_id uuid not null references public.menu_items(id),
  price_ore int not null default 0 check (price_ore between 0 and 1000000),
  sort int not null default 0,
  primary key (slot_id, item_id)
);

create index on public.menu_items (store_id, category_id);
create index on public.modifiers (group_id);
create index on public.meal_slots (meal_item_id);

do $$
declare t text;
begin
  foreach t in array array['menu_categories','menu_items','modifier_groups','modifiers',
                           'item_modifier_groups','meal_slots','meal_slot_options'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon, authenticated', t);
    execute format('grant select on table public.%I to authenticated', t);
    execute format('create policy %I on public.%I for select to authenticated using (private.is_store_member(store_id))',
                   t || '_select', t);
  end loop;
end $$;

-- ---------- write functions (owner/manager accounts only) ----------

create or replace function public.save_category(p_store uuid, p_id uuid, p_name text, p_sort int default 0, p_active boolean default true)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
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
end $$;

-- p_modifiers: [{"id": uuid|null, "name": text, "price_ore": int, "active": bool}]
-- Extras missing from the list are switched off (never deleted, so old receipts keep making sense).
create or replace function public.save_modifier_group(p_store uuid, p_id uuid, p_name text, p_max_select int, p_modifiers jsonb,
  p_active boolean default true)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; m jsonb; v_mid uuid; v_keep uuid[] := '{}'; i int := 0;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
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
end $$;

-- p_slots (meals only): [{"name": "Side", "options": [{"item_id": uuid, "price_ore": int}]}]
create or replace function public.save_item(p_store uuid, p_id uuid, p_category uuid, p_name text, p_kind text, p_price_ore int,
  p_active boolean, p_sort int, p_groups uuid[], p_slots jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; s jsonb; o jsonb; v_slot uuid; i int := 0; j int;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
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
end $$;

create or replace function public.set_item_active(p_store uuid, p_item uuid, p_active boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  update public.menu_items set active = p_active where id = p_item and store_id = p_store;
  if not found then raise exception 'menu item not found'; end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, case when p_active then 'item_available' else 'item_sold_out' end, 'menu_item', p_item::text, '{}');
end $$;

revoke all on function public.save_category(uuid,uuid,text,int,boolean) from public, anon;
revoke all on function public.save_modifier_group(uuid,uuid,text,int,jsonb,boolean) from public, anon;
revoke all on function public.save_item(uuid,uuid,uuid,text,text,int,boolean,int,uuid[],jsonb) from public, anon;
revoke all on function public.set_item_active(uuid,uuid,boolean) from public, anon;
grant execute on function public.save_category(uuid,uuid,text,int,boolean) to authenticated;
grant execute on function public.save_modifier_group(uuid,uuid,text,int,jsonb,boolean) to authenticated;
grant execute on function public.save_item(uuid,uuid,uuid,text,text,int,boolean,int,uuid[],jsonb) to authenticated;
grant execute on function public.set_item_active(uuid,uuid,boolean) to authenticated;
