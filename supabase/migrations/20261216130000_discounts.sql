-- Part 2: discounts and vouchers.
-- Ready-made discounts and vouchers are set up in the back office; the till only says which one applies to which line.
-- The database works out every amount, keeps a frozen record of each discount on a sale, and moms is on the discounted total.

-- ===== 1. Ready-made discounts =====
create table public.discounts (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  name text not null check (char_length(name) between 1 and 40),
  kind text not null check (kind in ('percent','amount')),
  value int not null check ((kind = 'percent' and value between 1 and 100) or (kind = 'amount' and value between 1 and 1000000)),
  applies text not null check (applies in ('order','item')),
  active boolean not null default true,
  sort int not null default 0,
  created_at timestamptz not null default now()
);

-- ===== 2. Vouchers (the full code is kept apart, readable only through voucher_code by a manager) =====
create table public.vouchers (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  name text not null check (char_length(name) between 1 and 40),
  kind text not null check (kind in ('percent','amount')),
  value int not null check ((kind = 'percent' and value between 1 and 100) or (kind = 'amount' and value between 1 and 1000000)),
  max_uses int check (max_uses >= 1),
  valid_until date not null,
  active boolean not null default true,
  code_last4 text not null,
  created_by uuid references public.staff(id),
  created_at timestamptz not null default now()
);
create table private.voucher_codes (
  voucher_id uuid primary key references public.vouchers(id),
  store_id uuid not null references public.stores(id),
  code text not null,
  lookup text not null,
  unique (store_id, lookup)
);
revoke all on private.voucher_codes from public, anon, authenticated;

-- ===== 3. Discounts on a sale (frozen once written) =====
create table public.sale_discounts (
  sale_id uuid not null references public.sales(id),
  store_id uuid not null references public.stores(id),
  n int not null,
  line_no int,                       -- the top-level line for an item discount; null for the whole order
  source text not null check (source in ('preset','custom','voucher')),
  ref_id uuid,                       -- the discount or voucher it came from
  name text not null,
  kind text not null check (kind in ('percent','amount')),
  value int not null,
  amount_ore int not null check (amount_ore >= 0),
  approved_by uuid references public.staff(id),
  primary key (sale_id, n)
);
create index sale_discounts_ref_idx on public.sale_discounts (ref_id);
create trigger sale_discounts_frozen before update or delete on public.sale_discounts for each row execute function private.frozen_guard();
create trigger sale_discounts_no_truncate before truncate on public.sale_discounts for each statement execute function private.frozen_guard();
create trigger sale_discounts_pending before insert on public.sale_discounts for each row execute function private.pending_only_guard();

do $$
declare t text;
begin
  foreach t in array array['discounts','vouchers','sale_discounts'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon, authenticated', t);
    execute format('grant select on table public.%I to authenticated', t);
    execute format('create policy %I on public.%I for select to authenticated using (private.is_store_member(store_id))',
                   t || '_select', t);
  end loop;
end $$;

-- ===== 4. Helpers =====
create function private.check_discount_value(p_kind text, p_value int) returns void
language plpgsql immutable set search_path = '' as $$
begin
  if p_kind not in ('percent','amount') then raise exception 'choose percent or kroner'; end if;
  if p_kind = 'percent' and (p_value is null or p_value < 1 or p_value > 100) then raise exception 'a percent discount is 1 to 100'; end if;
  if p_kind = 'amount' and (p_value is null or p_value < 1 or p_value > 1000000) then
    raise exception 'a discount amount must be between 0,01 and 10.000 kr.';
  end if;
end $$;

create function private.check_discount_name(p_name text) returns text
language plpgsql immutable set search_path = '' as $$
begin
  if p_name is null or char_length(btrim(p_name)) not between 1 and 40 then raise exception 'give it a name of 1 to 40 letters'; end if;
  return btrim(p_name);
end $$;

-- Codes are typed in any case, with or without spaces and dashes.
create function private.voucher_norm(p_code text) returns text
language sql immutable set search_path = '' as $$ select upper(regexp_replace(coalesce(p_code, ''), '[\s-]', '', 'g')) $$;

-- A voucher counts as used while its order waits for payment or is paid; a cancelled order frees it.
create function private.voucher_uses(p_voucher uuid) returns int
language sql stable security definer set search_path = '' as $$
  select count(*)::int from public.sale_discounts d join public.sales s on s.id = d.sale_id
  where d.source = 'voucher' and d.ref_id = p_voucher and s.status in ('pending','paid') $$;

-- Why a voucher can't be used today: null when it can.
create function private.voucher_problem(v public.vouchers) returns text
language sql stable security definer set search_path = '' as $$
  select case
    when not v.active then 'off'
    when private.business_day_at(v.store_id, now()) > v.valid_until then 'expired'
    when v.max_uses is not null and private.voucher_uses(v.id) >= v.max_uses then 'used_up'
  end $$;

-- ===== 5. Back office (managers and owner) =====
create function public.save_discount(p_store uuid, p_id uuid, p_name text, p_kind text, p_value int, p_applies text, p_active boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_name text;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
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
end $$;

create function public.save_voucher(p_store uuid, p_id uuid, p_name text, p_kind text, p_value int, p_max_uses int,
                                    p_valid_until date, p_active boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid; v_name text; v_code text; v_raw text; v_old public.vouchers;
  v_abc constant text := '23456789ABCDEFGHJKMNPQRSTUVWXYZ'; b bytea; i int;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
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
end $$;

create function public.voucher_code(p_store uuid, p_voucher uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare v_code text;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  select c.code into v_code from private.voucher_codes c where c.voucher_id = p_voucher and c.store_id = p_store;
  if v_code is null then raise exception 'voucher not found'; end if;
  insert into public.audit_log (store_id, action, entity, entity_id) values (p_store, 'voucher_code_shown', 'voucher', p_voucher::text);
  return v_code;
end $$;

create function public.list_vouchers(p_store uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name, 'kind', v.kind, 'value', v.value,
            'max_uses', v.max_uses, 'uses', private.voucher_uses(v.id), 'valid_until', v.valid_until, 'active', v.active,
            'code_last4', v.code_last4) order by v.created_at desc), '[]'::jsonb)
          from public.vouchers v where v.store_id = p_store);
end $$;

-- ===== 6. Till =====
-- Finds a voucher from a typed or scanned code; null when unknown.
create function private.find_voucher(p_store uuid, p_code text) returns public.vouchers
language sql stable security definer set search_path = '' as $$
  select v.* from private.voucher_codes c join public.vouchers v on v.id = c.voucher_id
  where c.store_id = p_store and c.lookup = private.code_fingerprint(p_store, 'voucher:' ||
    (select case when length(n) = 10 and left(n, 2) = 'HV' then substr(n, 3) else n end from private.voucher_norm(p_code) n)) $$;

create function public.check_voucher(p_token text, p_code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v public.vouchers; v_problem text;
begin
  select * into v_staff from private.session_staff(p_token);
  v := private.find_voucher(v_staff.store_id, p_code);
  v_problem := case when v.id is null then 'unknown' else private.voucher_problem(v) end;
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'voucher_checked', 'voucher', v.id::text,
          jsonb_build_object('ok', v_problem is null, 'reason', coalesce(v_problem, 'ok')));
  if v_problem is not null then return jsonb_build_object('ok', false, 'reason', v_problem); end if;
  return jsonb_build_object('ok', true, 'voucher_id', v.id, 'name', v.name, 'kind', v.kind, 'value', v.value);
end $$;

-- A manager's approval for one custom discount on one order, by this person on this account, for 10 minutes.
create table private.discount_approvals (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  manager_id uuid not null references public.staff(id),
  staff_id uuid not null references public.staff(id),
  user_id uuid not null,
  expires_at timestamptz not null,
  used_sale uuid references public.sales(id)
);
revoke all on private.discount_approvals from public, anon, authenticated;

create function public.approve_discount(p_token text, p_manager uuid, p_pin text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_mgr record; v_id uuid;
begin
  select * into v_staff from private.session_staff(p_token);
  if not exists (select 1 from public.staff st where st.id = p_manager and st.store_id = v_staff.store_id and st.active
                 and st.role in ('manager', 'owner')) then
    return jsonb_build_object('ok', false, 'reason', 'not_manager');
  end if;
  select * into v_mgr from public.verify_pin(p_manager, p_pin);
  if not v_mgr.ok then return jsonb_build_object('ok', false, 'reason', v_mgr.reason); end if;
  insert into private.discount_approvals (store_id, manager_id, staff_id, user_id, expires_at)
  values (v_staff.store_id, p_manager, v_staff.staff_id, auth.uid(), now() + interval '10 minutes') returning id into v_id;
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'discount_approved', 'staff', p_manager::text, jsonb_build_object('approval_id', v_id));
  return jsonb_build_object('ok', true, 'approval_id', v_id);
end $$;

-- ===== 7. Grants =====
revoke all on function private.check_discount_value(text, int), private.check_discount_name(text), private.voucher_norm(text),
  private.voucher_uses(uuid), private.voucher_problem(public.vouchers), private.find_voucher(uuid, text) from public, anon, authenticated;
revoke all on function public.save_discount(uuid, uuid, text, text, int, text, boolean),
  public.save_voucher(uuid, uuid, text, text, int, int, date, boolean), public.voucher_code(uuid, uuid), public.list_vouchers(uuid),
  public.check_voucher(text, text), public.approve_discount(text, uuid, text) from public, anon;
grant execute on function public.save_discount(uuid, uuid, text, text, int, text, boolean),
  public.save_voucher(uuid, uuid, text, text, int, int, date, boolean), public.voucher_code(uuid, uuid), public.list_vouchers(uuid),
  public.check_voucher(text, text), public.approve_discount(text, uuid, text) to authenticated;
