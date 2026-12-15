-- Harmony POS phase 1: stores, members, staff with hashed PINs, settings, audit log.
-- (Copy of the migration already applied to the Supabase project; kept here for reference and local tests.)
create extension if not exists pgcrypto with schema extensions;

create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

-- ===== Tables =====
create table public.stores (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 1 and 80),
  created_at timestamptz not null default now()
);

-- Sign-in accounts (Supabase Auth users) and what they may do in a store.
-- owner = full control, manager = day-to-day admin, till = the counter device account.
create table public.store_members (
  store_id uuid not null references public.stores(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check (role in ('owner','manager','till')),
  created_at timestamptz not null default now(),
  primary key (store_id, user_id)
);
create index store_members_user_idx on public.store_members (user_id);

-- Restaurant staff who sign in on the till with a PIN.
create table public.staff (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  display_name text not null check (length(trim(display_name)) between 1 and 60),
  role text not null check (role in ('cashier','manager','owner')),
  pin_hash text,
  failed_attempts int not null default 0,
  locked_until timestamptz,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (store_id, display_name)
);
create index staff_store_idx on public.staff (store_id);

create table public.settings (
  store_id uuid primary key references public.stores(id) on delete cascade,
  tax_rate numeric(5,2) not null default 0 check (tax_rate >= 0 and tax_rate <= 100),
  business_day_close time not null default '04:00',
  receipt_header text,
  receipt_footer text,
  currency text,
  timezone text,
  updated_at timestamptz not null default now()
);

create table public.audit_log (
  id bigint generated always as identity primary key,
  store_id uuid not null references public.stores(id) on delete cascade,
  staff_id uuid references public.staff(id) on delete set null,
  user_id uuid default auth.uid(),
  action text not null,
  entity text,
  entity_id text,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index audit_log_store_time_idx on public.audit_log (store_id, created_at desc);

-- ===== Access helpers (private schema: not callable from the API) =====
create function private.is_store_member(p_store uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.store_members sm where sm.store_id = p_store and sm.user_id = auth.uid());
$$;

create function private.is_store_admin(p_store uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.store_members sm
    where sm.store_id = p_store and sm.user_id = auth.uid() and sm.role in ('owner','manager'));
$$;

create function private.is_store_owner(p_store uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.store_members sm
    where sm.store_id = p_store and sm.user_id = auth.uid() and sm.role = 'owner');
$$;

revoke all on function private.is_store_member(uuid), private.is_store_admin(uuid), private.is_store_owner(uuid) from public, anon;
grant execute on function private.is_store_member(uuid), private.is_store_admin(uuid), private.is_store_owner(uuid) to authenticated;

-- ===== Row level security =====
alter table public.stores enable row level security;
alter table public.store_members enable row level security;
alter table public.staff enable row level security;
alter table public.settings enable row level security;
alter table public.audit_log enable row level security;

create policy stores_select on public.stores for select to authenticated
  using (private.is_store_member(id));
create policy stores_update on public.stores for update to authenticated
  using (private.is_store_owner(id)) with check (private.is_store_owner(id));

create policy members_select on public.store_members for select to authenticated
  using (user_id = auth.uid() or private.is_store_admin(store_id));

create policy staff_select on public.staff for select to authenticated
  using (private.is_store_member(store_id));

create policy settings_select on public.settings for select to authenticated
  using (private.is_store_member(store_id));
create policy settings_insert on public.settings for insert to authenticated
  with check (private.is_store_admin(store_id));
create policy settings_update on public.settings for update to authenticated
  using (private.is_store_admin(store_id)) with check (private.is_store_admin(store_id));

create policy audit_select on public.audit_log for select to authenticated
  using (private.is_store_admin(store_id));

-- ===== Table privileges (PIN hash is never readable) =====
revoke all on public.stores, public.store_members, public.staff, public.settings, public.audit_log from public, anon, authenticated;
grant select on public.stores to authenticated;
grant update (name) on public.stores to authenticated;
grant select on public.store_members to authenticated;
grant select (id, store_id, display_name, role, active, created_at) on public.staff to authenticated;
grant select, insert, update on public.settings to authenticated;
grant select on public.audit_log to authenticated;

-- ===== Functions the app calls =====
-- First-time setup: creates the one store and makes the caller its owner.
create function public.bootstrap_store(p_name text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if auth.uid() is null then
    raise exception 'sign in required' using errcode = '42501';
  end if;
  if exists (select 1 from public.stores) then
    raise exception 'a store already exists; ask the owner to add you' using errcode = '42501';
  end if;
  insert into public.stores (name) values (trim(p_name)) returning id into v_id;
  insert into public.store_members (store_id, user_id, role) values (v_id, auth.uid(), 'owner');
  insert into public.settings (store_id) values (v_id);
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (v_id, 'store_created', 'store', v_id::text, jsonb_build_object('name', trim(p_name)));
  return v_id;
end;
$$;

-- Owner links an existing sign-in account (by email) to the store as manager or till.
create function public.add_member(p_store uuid, p_email text, p_role text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_user uuid;
begin
  if not private.is_store_owner(p_store) then
    raise exception 'only the owner can add accounts' using errcode = '42501';
  end if;
  if p_role not in ('manager','till') then
    raise exception 'role must be manager or till';
  end if;
  select u.id into v_user from auth.users u where lower(u.email) = lower(trim(p_email));
  if v_user is null then
    raise exception 'no account with that email; create it in Supabase Authentication first';
  end if;
  insert into public.store_members (store_id, user_id, role) values (p_store, v_user, p_role)
  on conflict (store_id, user_id) do update set role = excluded.role
  where public.store_members.role <> 'owner';
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'member_added', 'store_member', v_user::text, jsonb_build_object('role', p_role));
end;
$$;

create function public.upsert_staff(
  p_store uuid, p_staff uuid, p_name text, p_role text,
  p_pin text default null, p_active boolean default true
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_owner boolean;
  v_existing_role text;
begin
  if not private.is_store_admin(p_store) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  if p_role not in ('cashier','manager','owner') then
    raise exception 'invalid role';
  end if;
  if p_pin is not null and p_pin !~ '^[0-9]{4,6}$' then
    raise exception 'PIN must be 4 to 6 digits';
  end if;
  v_owner := private.is_store_owner(p_store);
  if p_role = 'owner' and not v_owner then
    raise exception 'only the owner can assign the owner role' using errcode = '42501';
  end if;

  if p_staff is null then
    if p_pin is null then
      raise exception 'a PIN is required for new staff';
    end if;
    insert into public.staff (store_id, display_name, role, pin_hash, active)
    values (p_store, trim(p_name), p_role, extensions.crypt(p_pin, extensions.gen_salt('bf')), p_active)
    returning id into v_id;
    insert into public.audit_log (store_id, action, entity, entity_id, details)
    values (p_store, 'staff_created', 'staff', v_id::text, jsonb_build_object('name', trim(p_name), 'role', p_role));
  else
    select st.role into v_existing_role from public.staff st where st.id = p_staff and st.store_id = p_store;
    if not found then
      raise exception 'staff member not found';
    end if;
    if v_existing_role = 'owner' and not v_owner then
      raise exception 'only the owner can change an owner' using errcode = '42501';
    end if;
    update public.staff st set
      display_name = trim(p_name),
      role = p_role,
      active = p_active,
      pin_hash = case when p_pin is null then st.pin_hash else extensions.crypt(p_pin, extensions.gen_salt('bf')) end,
      failed_attempts = case when p_pin is null then st.failed_attempts else 0 end,
      locked_until = case when p_pin is null then st.locked_until else null end
    where st.id = p_staff;
    v_id := p_staff;
    insert into public.audit_log (store_id, action, entity, entity_id, details)
    values (p_store, 'staff_updated', 'staff', v_id::text,
      jsonb_build_object('name', trim(p_name), 'role', p_role, 'active', p_active, 'pin_changed', p_pin is not null));
  end if;
  return v_id;
end;
$$;

create function public.verify_pin(p_staff uuid, p_pin text)
returns table (ok boolean, member_id uuid, member_name text, member_role text, reason text)
language plpgsql security definer set search_path = '' as $$
declare
  r public.staff%rowtype;
begin
  select * into r from public.staff s where s.id = p_staff for update;
  if not found or not r.active or not private.is_store_member(r.store_id) then
    return query select false, null::uuid, null::text, null::text, 'invalid'::text;
    return;
  end if;
  if r.locked_until is not null and r.locked_until > now() then
    return query select false, null::uuid, null::text, null::text, 'locked'::text;
    return;
  end if;

  if r.pin_hash is not null and r.pin_hash = extensions.crypt(p_pin, r.pin_hash) then
    update public.staff s set failed_attempts = 0, locked_until = null where s.id = r.id;
    insert into public.audit_log (store_id, staff_id, action, entity, entity_id)
    values (r.store_id, r.id, 'pin_login', 'staff', r.id::text);
    return query select true, r.id, r.display_name, r.role, 'ok'::text;
  else
    update public.staff s set
      failed_attempts = case when s.failed_attempts + 1 >= 5 then 0 else s.failed_attempts + 1 end,
      locked_until = case when s.failed_attempts + 1 >= 5 then now() + interval '5 minutes' else s.locked_until end
    where s.id = r.id;
    insert into public.audit_log (store_id, staff_id, action, entity, entity_id)
    values (r.store_id, r.id, 'pin_failed', 'staff', r.id::text);
    return query select false, null::uuid, null::text, null::text, 'invalid'::text;
  end if;
end;
$$;

create function public.log_action(
  p_store uuid, p_staff uuid, p_action text,
  p_entity text default null, p_entity_id text default null, p_details jsonb default '{}'::jsonb
) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_store_member(p_store) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  if p_staff is not null and not exists (select 1 from public.staff st where st.id = p_staff and st.store_id = p_store) then
    raise exception 'staff member not in this store';
  end if;
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (p_store, p_staff, p_action, p_entity, p_entity_id, coalesce(p_details, '{}'::jsonb));
end;
$$;

revoke all on function public.bootstrap_store(text) from public, anon;
revoke all on function public.add_member(uuid, text, text) from public, anon;
revoke all on function public.upsert_staff(uuid, uuid, text, text, text, boolean) from public, anon;
revoke all on function public.verify_pin(uuid, text) from public, anon;
revoke all on function public.log_action(uuid, uuid, text, text, text, jsonb) from public, anon;
grant execute on function public.bootstrap_store(text) to authenticated;
grant execute on function public.add_member(uuid, text, text) to authenticated;
grant execute on function public.upsert_staff(uuid, uuid, text, text, text, boolean) to authenticated;
grant execute on function public.verify_pin(uuid, text) to authenticated;
grant execute on function public.log_action(uuid, uuid, text, text, text, jsonb) to authenticated;
