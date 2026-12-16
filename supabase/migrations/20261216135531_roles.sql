-- Roles the owner can change.
-- Each shop has roles: Owner (always everything, locked) and roles the owner names and ticks permissions for.
-- Every staff member has one role. staff.role stays as a derived level (owner / manager / cashier) for older code.

-- ===== The permission list (same order as src/perms.ts) =====
create function private.perm_keys() returns text[]
language sql immutable set search_path = '' as $$
  select array['orders_today','orders_past','refund_self','approve','kitchen','bo_menu','bo_ingredients',
               'bo_discounts','bo_giftcards','bo_card','bo_reports','bo_history','bo_staff']::text[]
$$;

create table public.roles (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  name text not null check (length(name) between 1 and 30 and name = btrim(name)),
  kind text not null default 'custom' check (kind in ('owner','custom')),
  perms text[] not null default '{}' check (perms <@ private.perm_keys()),
  sort int not null default 0,
  created_at timestamptz not null default now()
);
create unique index roles_name_idx on public.roles (store_id, lower(name));
create unique index roles_one_owner_idx on public.roles (store_id) where kind = 'owner';
alter table public.roles enable row level security;
create policy roles_select on public.roles for select using (private.is_store_member(store_id));
revoke all on public.roles from public, anon, authenticated;
grant select on public.roles to authenticated;

-- Owner, Manager and Cashier, ticked as the app worked before roles could be changed.
create function private.seed_roles(p_store uuid) returns void
language sql security definer set search_path = '' as $$
  insert into public.roles (store_id, name, kind, perms, sort) values
    (p_store, 'Owner', 'owner', private.perm_keys(), 0),
    (p_store, 'Manager', 'custom', array_remove(private.perm_keys(), 'refund_self'), 1),
    (p_store, 'Cashier', 'custom', array['orders_today'], 2)
  on conflict do nothing;
$$;

create function private.seed_roles_trigger() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform private.seed_roles(new.id);
  return new;
end $$;
create trigger stores_seed_roles after insert on public.stores for each row execute function private.seed_roles_trigger();
select private.seed_roles(s.id) from public.stores s;

-- The level older code reads: owner, manager (anything beyond the till) or cashier.
create function private.role_level(p_role uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case when r.kind = 'owner' then 'owner'
              when r.perms && array['approve','kitchen','bo_menu','bo_ingredients','bo_discounts','bo_giftcards',
                                    'bo_card','bo_reports','bo_history','bo_staff'] then 'manager'
              else 'cashier' end
  from public.roles r where r.id = p_role;
$$;

-- ===== Staff get a role =====
alter table public.staff add column role_id uuid references public.roles(id);

-- Rows written without a role (older code, the first fill below) get the seeded role matching their level;
-- staff.role always follows the role.
create function private.staff_role_sync() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.role_id is null then
    select r.id into new.role_id from public.roles r
    where r.store_id = new.store_id
      and case new.role when 'owner' then r.kind = 'owner'
                        when 'manager' then r.kind = 'custom' and lower(r.name) = 'manager'
                        else r.kind = 'custom' and lower(r.name) = 'cashier' end;
    if new.role_id is null then raise exception 'role not found'; end if;
  elsif not exists (select 1 from public.roles r where r.id = new.role_id and r.store_id = new.store_id) then
    raise exception 'role not found';
  end if;
  new.role := private.role_level(new.role_id);
  return new;
end $$;
create trigger staff_role_sync before insert or update on public.staff for each row execute function private.staff_role_sync();

update public.staff set role_id = null;  -- fires the trigger: each person gets the seeded role of their level
alter table public.staff alter column role_id set not null;
create index staff_role_idx on public.staff (role_id);
grant select (role_id) on public.staff to authenticated;

-- The person's ticks (the Owner role has them all).
create function private.staff_perms(p_staff uuid) returns text[]
language sql stable security definer set search_path = '' as $$
  select case when r.kind = 'owner' then private.perm_keys() else r.perms end
  from public.staff st join public.roles r on r.id = st.role_id where st.id = p_staff;
$$;

-- When a role's ticks change, its people's level follows.
create function private.role_perms_changed() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.staff st set role_id = st.role_id where st.role_id = new.id;
  return new;
end $$;
create trigger roles_perms_changed after update of perms on public.roles for each row execute function private.role_perms_changed();

-- ===== Changing roles: the owner only =====
create function public.save_role(p_store uuid, p_id uuid, p_name text, p_perms text[]) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_name text := btrim(coalesce(p_name, '')); v_perms text[]; v_kind text; v_id uuid;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  if not private.is_store_owner(p_store) then raise exception 'only the owner can change roles' using errcode = '42501'; end if;
  if p_id is not null then
    select r.kind into v_kind from public.roles r where r.id = p_id and r.store_id = p_store;
    if not found then raise exception 'role not found'; end if;
    if v_kind = 'owner' then raise exception 'the owner role cannot be changed'; end if;
  end if;
  if v_name = '' then raise exception 'a role needs a name'; end if;
  if length(v_name) > 30 then raise exception 'a role name can be at most 30 letters'; end if;
  if not (coalesce(p_perms, '{}') <@ private.perm_keys()) then raise exception 'unknown permission'; end if;
  if exists (select 1 from public.roles r where r.store_id = p_store and lower(r.name) = lower(v_name) and r.id is distinct from p_id) then
    raise exception 'a role with that name already exists';
  end if;
  -- Kept in the list's order, each once.
  select coalesce(array_agg(k order by i), '{}') into v_perms
  from unnest(private.perm_keys()) with ordinality as u(k, i) where k = any(coalesce(p_perms, '{}'));
  if p_id is null then
    insert into public.roles (store_id, name, kind, perms, sort)
    values (p_store, v_name, 'custom', v_perms, (select coalesce(max(r.sort), 0) + 1 from public.roles r where r.store_id = p_store))
    returning id into v_id;
  else
    update public.roles r set name = v_name, perms = v_perms where r.id = p_id returning id into v_id;
  end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'role_saved', 'role', v_id::text, jsonb_build_object('name', v_name, 'perms', to_jsonb(v_perms)));
  return v_id;
end $$;

create function public.delete_role(p_store uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_role record;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  if not private.is_store_owner(p_store) then raise exception 'only the owner can change roles' using errcode = '42501'; end if;
  select r.* into v_role from public.roles r where r.id = p_id and r.store_id = p_store;
  if not found then raise exception 'role not found'; end if;
  if v_role.kind = 'owner' then raise exception 'the owner role cannot be changed'; end if;
  if exists (select 1 from public.staff st where st.role_id = p_id) then raise exception 'that role is still given to someone'; end if;
  delete from public.roles r where r.id = p_id;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'role_deleted', 'role', p_id::text, jsonb_build_object('name', v_role.name));
end $$;

-- ===== Adding and editing staff: a role from the shop's list instead of a fixed word =====
drop function public.upsert_staff(uuid, uuid, text, text, text, boolean);
create function public.upsert_staff(
  p_store uuid, p_staff uuid, p_name text, p_role_id uuid,
  p_pin text default null, p_active boolean default true
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_owner boolean;
  v_existing_role text;
  v_role record;
begin
  if not private.is_store_admin(p_store) then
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
$$;

-- ===== Sign-in hands back the person's ticks =====
drop function public.start_staff_session(uuid, text);
create function public.start_staff_session(p_staff uuid, p_pin text)
returns table (ok boolean, token text, member_id uuid, member_name text, member_role text, reason text, member_perms text[])
language plpgsql security definer set search_path = '' as $$
declare v record; v_store uuid; v_has_code boolean;
begin
  select st.store_id, st.code_lookup is not null into v_store, v_has_code from public.staff st where st.id = p_staff;
  if v_has_code and private.is_store_member(v_store) then
    return query select false, null::text, null::uuid, null::text, null::text, 'use_code'::text, null::text[];
    return;
  end if;
  select * into v from public.verify_pin(p_staff, p_pin);
  if not v.ok then
    return query select false, null::text, null::uuid, null::text, null::text, v.reason, null::text[];
    return;
  end if;
  return query select true, private.new_staff_session(v_store, p_staff), v.member_id, v.member_name, v.member_role, 'ok'::text,
    private.staff_perms(p_staff);
end $$;

drop function public.start_staff_session_by_code(uuid, text);
create function public.start_staff_session_by_code(p_store uuid, p_code text)
returns table (ok boolean, token text, member_id uuid, member_name text, member_role text, reason text, member_perms text[])
language plpgsql security definer set search_path = '' as $$
declare st public.staff%rowtype;
begin
  if auth.uid() is null or not private.is_store_member(p_store) then
    return query select false, null::text, null::uuid, null::text, null::text, 'invalid'::text, null::text[];
    return;
  end if;
  -- Taking the row lock makes two tills typing at once count one after the other.
  insert into private.code_throttle (store_id, user_id) values (p_store, auth.uid()) on conflict do nothing;
  perform 1 from private.code_throttle c where c.store_id = p_store and c.user_id = auth.uid() for update;
  if private.till_paused(p_store) then
    return query select false, null::text, null::uuid, null::text, null::text, 'paused'::text, null::text[];
    return;
  end if;

  if p_code ~ '^[0-9]{6}$' then
    select * into st from public.staff s
    where s.store_id = p_store and s.active and s.code_lookup = private.code_fingerprint(p_store, p_code);
  end if;
  if st.id is null or st.pin_hash is distinct from extensions.crypt(p_code, st.pin_hash) then
    perform private.code_failed(p_store);
    return query select false, null::text, null::uuid, null::text, null::text, 'invalid'::text, null::text[];
    return;
  end if;

  insert into public.audit_log (store_id, staff_id, action, entity, entity_id)
  values (p_store, st.id, 'code_login', 'staff', st.id::text);
  return query select true, private.new_staff_session(p_store, st.id), st.id, st.display_name, st.role, 'ok'::text,
    private.staff_perms(st.id);
end $$;

revoke all on function private.perm_keys(), private.seed_roles(uuid), private.seed_roles_trigger(), private.role_level(uuid),
  private.staff_perms(uuid), private.staff_role_sync(), private.role_perms_changed() from public, anon, authenticated;
revoke all on function public.save_role(uuid, uuid, text, text[]), public.delete_role(uuid, uuid),
  public.upsert_staff(uuid, uuid, text, uuid, text, boolean),
  public.start_staff_session(uuid, text), public.start_staff_session_by_code(uuid, text) from public, anon;
grant execute on function public.save_role(uuid, uuid, text, text[]), public.delete_role(uuid, uuid),
  public.upsert_staff(uuid, uuid, text, uuid, text, boolean),
  public.start_staff_session(uuid, text), public.start_staff_session_by_code(uuid, text) to authenticated;
