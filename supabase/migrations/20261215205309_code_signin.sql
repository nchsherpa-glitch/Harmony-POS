-- Code sign-in: staff type only their personal 6-digit code; the database finds who it is.
-- The code is never stored readable: a bcrypt hash (to check it) and a keyed fingerprint (to find the person).

-- ===== 1. Hidden code fingerprint per staff member =====
alter table public.staff add column code_lookup text;
create unique index staff_code_unique on public.staff (store_id, code_lookup) where code_lookup is not null;
-- authenticated can only read the columns granted in step 1 (never pin_hash or code_lookup).

-- One secret key per shop for the fingerprint. Nobody can read it through the API.
create table private.store_keys (
  store_id uuid primary key references public.stores(id) on delete cascade,
  code_key text not null
);
revoke all on private.store_keys from public, anon, authenticated;

create function private.code_fingerprint(p_store uuid, p_code text) returns text
language plpgsql security definer set search_path = '' as $$
declare v_key text;
begin
  select k.code_key into v_key from private.store_keys k where k.store_id = p_store;
  if v_key is null then
    insert into private.store_keys (store_id, code_key)
    values (p_store, encode(extensions.gen_random_bytes(32), 'hex'))
    on conflict (store_id) do nothing;
    select k.code_key into v_key from private.store_keys k where k.store_id = p_store;
  end if;
  return encode(extensions.hmac(p_code, v_key, 'sha256'), 'hex');
end $$;

-- Is this code already someone else's in the shop? A "yes" counts as a wrong code (see code_failed),
-- so nobody can find other people's codes by trying codes one after another.
create function private.code_taken(p_store uuid, p_staff uuid, p_code text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare v_fp text;
begin
  if p_code is null or p_code !~ '^[0-9]{6}$' then raise exception 'a code is 6 numbers'; end if;
  v_fp := private.code_fingerprint(p_store, p_code);
  return exists (select 1 from public.staff st where st.store_id = p_store and st.code_lookup = v_fp
    and st.id is distinct from p_staff);
end $$;

-- Sets a person's code (both hashes). Callers check code_taken first.
create function private.set_code(p_store uuid, p_staff uuid, p_code text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update public.staff st set pin_hash = extensions.crypt(p_code, extensions.gen_salt('bf')),
    code_lookup = private.code_fingerprint(p_store, p_code), failed_attempts = 0, locked_until = null
  where st.id = p_staff and st.store_id = p_store;
end $$;

-- ===== 2. Staff records: the "PIN" set in the back office is now the 6-digit code =====
create or replace function public.upsert_staff(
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
  if p_role = 'owner' and not v_owner then
    raise exception 'only the owner can assign the owner role' using errcode = '42501';
  end if;

  if p_staff is null then
    if p_pin is null then
      raise exception 'a code is required for new staff';
    end if;
    insert into public.staff (store_id, display_name, role, active)
    values (p_store, trim(p_name), p_role, p_active)
    returning id into v_id;
    if p_active then perform private.set_code(p_store, v_id, p_pin);
    else update public.staff set pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf')) where id = v_id; end if;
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
    update public.staff st set display_name = trim(p_name), role = p_role, active = p_active
    where st.id = p_staff;
    if p_pin is not null and p_active then perform private.set_code(p_store, p_staff, p_pin); end if;
    -- An inactive person's code is freed for someone else.
    if not p_active then update public.staff st set code_lookup = null where st.id = p_staff; end if;
    v_id := p_staff;
    insert into public.audit_log (store_id, action, entity, entity_id, details)
    values (p_store, 'staff_updated', 'staff', v_id::text,
      jsonb_build_object('name', trim(p_name), 'role', p_role, 'active', p_active, 'pin_changed', p_pin is not null and p_active));
  end if;
  return v_id;
end;
$$;

-- ===== 3. Sessions =====
create function private.new_staff_session(p_store uuid, p_staff uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare v_token text;
begin
  -- A new sign-in on this till closes any back office left open on it.
  delete from private.back_office_access b where b.store_id = p_store and b.user_id = auth.uid();
  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  insert into public.staff_sessions (store_id, staff_id, user_id, token_hash, expires_at)
  values (p_store, p_staff, auth.uid(), encode(extensions.digest(v_token, 'sha256'), 'hex'), now() + interval '12 hours');
  return v_token;
end $$;

-- Old way (name + PIN): only for people who have not chosen a code yet.
create or replace function public.start_staff_session(p_staff uuid, p_pin text)
returns table (ok boolean, token text, member_id uuid, member_name text, member_role text, reason text)
language plpgsql security definer set search_path = '' as $$
declare v record; v_store uuid; v_has_code boolean;
begin
  select st.store_id, st.code_lookup is not null into v_store, v_has_code from public.staff st where st.id = p_staff;
  if v_has_code and private.is_store_member(v_store) then
    return query select false, null::text, null::uuid, null::text, null::text, 'use_code'::text;
    return;
  end if;
  select * into v from public.verify_pin(p_staff, p_pin);
  if not v.ok then
    return query select false, null::text, null::uuid, null::text, null::text, v.reason;
    return;
  end if;
  return query select true, private.new_staff_session(v_store, p_staff), v.member_id, v.member_name, v.member_role, 'ok'::text;
end $$;

-- Wrong codes are counted per shop and signed-in account. 5 wrong within 15 minutes pause the till:
-- 1, then 5, then 15 minutes. A correct code in between does not wipe the count; an hour without wrong codes does.
create table private.code_throttle (
  store_id uuid not null references public.stores(id) on delete cascade,
  user_id uuid not null,
  fails int not null default 0,
  strikes int not null default 0,
  paused_until timestamptz,
  last_failed_at timestamptz,
  primary key (store_id, user_id)
);
revoke all on private.code_throttle from public, anon, authenticated;

create function private.till_paused(p_store uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.code_throttle c
    where c.store_id = p_store and c.user_id = auth.uid() and c.paused_until > now());
$$;

-- Counts one wrong code (or one "taken" answer) for this till; pauses it at the 5th.
create function private.code_failed(p_store uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare th private.code_throttle%rowtype; v_min int;
begin
  insert into private.code_throttle (store_id, user_id) values (p_store, auth.uid()) on conflict do nothing;
  select * into th from private.code_throttle c where c.store_id = p_store and c.user_id = auth.uid() for update;
  if th.last_failed_at is null or th.last_failed_at < now() - interval '15 minutes' then th.fails := 0; end if;
  if th.last_failed_at is null or th.last_failed_at < now() - interval '1 hour' then th.strikes := 0; end if;
  th.fails := th.fails + 1;
  insert into public.audit_log (store_id, action, entity) values (p_store, 'code_failed', 'till');
  if th.fails >= 5 then
    th.fails := 0;
    th.strikes := th.strikes + 1;
    v_min := case th.strikes when 1 then 1 when 2 then 5 else 15 end;
    th.paused_until := now() + make_interval(mins => v_min);
    insert into public.audit_log (store_id, action, entity, details)
    values (p_store, 'till_paused', 'till', jsonb_build_object('minutes', v_min));
  end if;
  update private.code_throttle c set fails = th.fails, strikes = th.strikes, paused_until = th.paused_until,
    last_failed_at = now()
  where c.store_id = p_store and c.user_id = auth.uid();
end $$;

create function public.start_staff_session_by_code(p_store uuid, p_code text)
returns table (ok boolean, token text, member_id uuid, member_name text, member_role text, reason text)
language plpgsql security definer set search_path = '' as $$
declare st public.staff%rowtype;
begin
  if auth.uid() is null or not private.is_store_member(p_store) then
    return query select false, null::text, null::uuid, null::text, null::text, 'invalid'::text;
    return;
  end if;
  -- Taking the row lock makes two tills typing at once count one after the other.
  insert into private.code_throttle (store_id, user_id) values (p_store, auth.uid()) on conflict do nothing;
  perform 1 from private.code_throttle c where c.store_id = p_store and c.user_id = auth.uid() for update;
  if private.till_paused(p_store) then
    return query select false, null::text, null::uuid, null::text, null::text, 'paused'::text;
    return;
  end if;

  if p_code ~ '^[0-9]{6}$' then
    select * into st from public.staff s
    where s.store_id = p_store and s.active and s.code_lookup = private.code_fingerprint(p_store, p_code);
  end if;
  if st.id is null or st.pin_hash is distinct from extensions.crypt(p_code, st.pin_hash) then
    perform private.code_failed(p_store);
    return query select false, null::text, null::uuid, null::text, null::text, 'invalid'::text;
    return;
  end if;

  insert into public.audit_log (store_id, staff_id, action, entity, entity_id)
  values (p_store, st.id, 'code_login', 'staff', st.id::text);
  return query select true, private.new_staff_session(p_store, st.id), st.id, st.display_name, st.role, 'ok'::text;
end $$;

-- Who still has to choose a code (shown on the "first time with codes?" list).
create function public.staff_without_code(p_store uuid) returns table (id uuid, display_name text)
language sql stable security definer set search_path = '' as $$
  select st.id, st.display_name from public.staff st
  where st.store_id = p_store and st.active and st.code_lookup is null and private.is_store_member(p_store)
  order by st.display_name;
$$;

-- A person signed in the old way chooses their own code (once; after that a manager changes it).
-- Answers 'ok', 'taken' (counts as a wrong code) or 'paused'.
create function public.set_own_code(p_token text, p_code text) returns text
language plpgsql security definer set search_path = '' as $$
declare v_staff record;
begin
  select * into v_staff from private.session_staff(p_token);
  if exists (select 1 from public.staff st where st.id = v_staff.staff_id and st.code_lookup is not null) then
    raise exception 'you already have a code; ask a manager to change it';
  end if;
  if p_code is null or p_code !~ '^[0-9]{6}$' then raise exception 'a code is 6 numbers'; end if;
  if private.till_paused(v_staff.store_id) then return 'paused'; end if;
  if private.code_taken(v_staff.store_id, v_staff.staff_id, p_code) then
    perform private.code_failed(v_staff.store_id);
    return 'taken';
  end if;
  perform private.set_code(v_staff.store_id, v_staff.staff_id, p_code);
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id)
  values (v_staff.store_id, v_staff.staff_id, 'code_set', 'staff', v_staff.staff_id::text);
  return 'ok';
end $$;

revoke all on function private.code_fingerprint(uuid, text), private.set_code(uuid, uuid, text),
  private.code_taken(uuid, uuid, text), private.till_paused(uuid), private.code_failed(uuid),
  private.new_staff_session(uuid, uuid) from public, anon, authenticated;
revoke all on function public.start_staff_session_by_code(uuid, text), public.staff_without_code(uuid),
  public.set_own_code(text, text) from public, anon;
grant execute on function public.start_staff_session_by_code(uuid, text), public.staff_without_code(uuid),
  public.set_own_code(text, text) to authenticated;

-- ===== 4. Back office and kitchen: managers and owners only =====
-- The back office opens on this account only after a manager or owner typed their code (2 hours, or until closed).
create table private.back_office_access (
  store_id uuid not null references public.stores(id) on delete cascade,
  user_id uuid not null,
  staff_id uuid references public.staff(id) on delete cascade,
  role text not null check (role in ('manager','owner')),
  expires_at timestamptz not null,
  primary key (store_id, user_id)
);
revoke all on private.back_office_access from public, anon, authenticated;

-- First-time setup: until the shop has an active manager or owner (someone who can open the back office with a code),
-- the owner/manager account may set up staff and menu without one.
-- Otherwise the back office is open only while the person who unlocked it is still an active manager or owner.
create function private.unlock_role(p_store uuid) returns text
language sql stable security definer set search_path = '' as $$
  select st.role from private.back_office_access b
  join public.staff st on st.id = b.staff_id and st.store_id = b.store_id and st.active and st.role in ('manager','owner')
  where b.store_id = p_store and b.user_id = auth.uid() and b.expires_at > now();
$$;

create or replace function private.is_store_admin(p_store uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.store_members sm
    where sm.store_id = p_store and sm.user_id = auth.uid() and sm.role in ('owner','manager'))
  and (private.unlock_role(p_store) is not null
       or not exists (select 1 from public.staff st where st.store_id = p_store and st.active and st.role in ('manager','owner')));
$$;

-- Owner rights need the owner's own code; a shop with no owner on the staff list accepts a manager's code
-- on the owner's account (so the owner can still add themselves as owner).
create or replace function private.is_store_owner(p_store uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.store_members sm
    where sm.store_id = p_store and sm.user_id = auth.uid() and sm.role = 'owner')
  and (private.unlock_role(p_store) = 'owner'
       or (private.unlock_role(p_store) = 'manager'
           and not exists (select 1 from public.staff st where st.store_id = p_store and st.active and st.role = 'owner'))
       or not exists (select 1 from public.staff st where st.store_id = p_store and st.active and st.role in ('manager','owner')));
$$;

-- Owner-only actions say "back office closed" when it closed, before "only the owner".
create or replace function public.add_member(p_store uuid, p_email text, p_role text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_user uuid;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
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

create or replace function public.save_settings(p_store uuid, p_name text, p_address text, p_cvr text, p_phone text,
                                     p_header text, p_footer text, p_tax_rate numeric, p_day_close time) returns void
language plpgsql security definer set search_path = '' as $$
declare v_old record; v_name text; v_new jsonb; v_old_j jsonb; v_changes jsonb := '{}'::jsonb; k text; v_p record;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  if not private.is_store_owner(p_store) then raise exception 'only the owner can change settings'; end if;
  p_name := trim(coalesce(p_name, ''));
  p_address := nullif(trim(coalesce(p_address, '')), '');
  p_cvr := nullif(regexp_replace(coalesce(p_cvr, ''), '\s', '', 'g'), '');
  p_phone := nullif(trim(coalesce(p_phone, '')), '');
  p_header := nullif(trim(coalesce(p_header, '')), '');
  p_footer := nullif(trim(coalesce(p_footer, '')), '');
  if length(p_name) not between 1 and 80 then raise exception 'the shop name must be 1 to 80 characters'; end if;
  if length(p_address) > 200 then raise exception 'the address is too long'; end if;
  if p_cvr !~ '^[0-9]{8}$' then raise exception 'a CVR number has 8 digits'; end if;
  if length(p_phone) > 30 then raise exception 'the phone number is too long'; end if;
  if length(p_header) > 300 or length(p_footer) > 300 then raise exception 'receipt texts can be at most 300 characters'; end if;
  if p_tax_rate is null or p_tax_rate < 0 or p_tax_rate > 100 then raise exception 'the tax rate must be between 0 and 100'; end if;
  if p_day_close is null or p_day_close > time '08:00' then raise exception 'the day must end between 00:00 and 08:00'; end if;

  select s.* into v_old from public.settings s where s.store_id = p_store for update;
  if not found then raise exception 'settings not found'; end if;
  select st.name into v_name from public.stores st where st.id = p_store for update;

  if v_old.tax_rate is distinct from p_tax_rate or v_old.business_day_close is distinct from p_day_close then
    select * into v_p from private.open_period(p_store);
    if v_p.to_seq >= v_p.from_seq or exists (select 1 from public.sales s where s.store_id = p_store and s.status = 'pending') then
      raise exception 'the tax rate and day end can only be changed right after closing the day (Z report), before the next sale';
    end if;
  end if;

  v_old_j := jsonb_build_object('name', v_name, 'address', v_old.address, 'cvr', v_old.cvr, 'phone', v_old.phone,
    'receipt_header', v_old.receipt_header, 'receipt_footer', v_old.receipt_footer, 'tax_rate', v_old.tax_rate,
    'business_day_close', v_old.business_day_close);
  v_new := jsonb_build_object('name', p_name, 'address', p_address, 'cvr', p_cvr, 'phone', p_phone,
    'receipt_header', p_header, 'receipt_footer', p_footer, 'tax_rate', p_tax_rate, 'business_day_close', p_day_close);
  for k in select jsonb_object_keys(v_new) loop
    if (v_old_j -> k) is distinct from (v_new -> k) then
      v_changes := v_changes || jsonb_build_object(k, jsonb_build_object('from', v_old_j -> k, 'to', v_new -> k));
    end if;
  end loop;
  if v_changes = '{}'::jsonb then return; end if;

  update public.stores set name = p_name where id = p_store and name is distinct from p_name;
  update public.settings set address = p_address, cvr = p_cvr, phone = p_phone, receipt_header = p_header,
    receipt_footer = p_footer, tax_rate = p_tax_rate, business_day_close = p_day_close, updated_at = now()
  where store_id = p_store;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'settings_saved', 'settings', p_store::text, v_changes);
end $$;

create function public.open_back_office(p_token text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_staff record;
begin
  select * into v_staff from private.session_staff(p_token);
  if v_staff.role not in ('manager','owner') then
    raise exception 'only a manager or the owner can open the back office' using errcode = '42501';
  end if;
  insert into private.back_office_access (store_id, user_id, staff_id, role, expires_at)
  values (v_staff.store_id, auth.uid(), v_staff.staff_id, v_staff.role, now() + interval '2 hours')
  on conflict (store_id, user_id) do update
    set staff_id = excluded.staff_id, role = excluded.role, expires_at = excluded.expires_at;
  insert into public.audit_log (store_id, staff_id, action, entity)
  values (v_staff.store_id, v_staff.staff_id, 'back_office_opened', 'back_office');
end $$;

create function public.close_back_office(p_store uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_staff uuid;
begin
  delete from private.back_office_access b where b.store_id = p_store and b.user_id = auth.uid()
  returning b.staff_id into v_staff;
  if found then
    insert into public.audit_log (store_id, staff_id, action, entity)
    values (p_store, v_staff, 'back_office_closed', 'back_office');
  end if;
end $$;

create or replace function public.set_ticket_status(p_token text, p_sale uuid, p_status text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_old text; v_no int;
begin
  select * into v_staff from private.session_staff(p_token);
  if v_staff.role not in ('manager','owner') then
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
end $$;

-- Ending a sign-in also closes the back office it opened on this till.
create or replace function public.end_staff_session(p_token text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_store uuid;
begin
  update public.staff_sessions set ended_at = now()
  where token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex') and user_id = auth.uid() and ended_at is null
  returning store_id into v_store;
  if v_store is not null then
    delete from private.back_office_access b where b.store_id = v_store and b.user_id = auth.uid();
  end if;
end $$;

revoke all on function private.unlock_role(uuid) from public, anon, authenticated;
revoke all on function public.open_back_office(text), public.close_back_office(uuid) from public, anon;
grant execute on function public.open_back_office(text), public.close_back_office(uuid) to authenticated;
