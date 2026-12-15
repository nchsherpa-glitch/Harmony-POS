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
  kind text not null,                 -- what the manager approved: exactly this kind and value,
  value int not null,
  scope text not null check (scope in ('order','item')),  -- on the whole order or on one item
  expires_at timestamptz not null,
  used_sale uuid references public.sales(id)
);
revoke all on private.discount_approvals from public, anon, authenticated;

create function public.approve_discount(p_token text, p_manager uuid, p_pin text, p_kind text, p_value int, p_scope text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_mgr record; v_id uuid;
begin
  select * into v_staff from private.session_staff(p_token);
  perform private.check_discount_value(p_kind, p_value);
  if p_scope is null or p_scope not in ('order','item') then raise exception 'choose whole order or one item'; end if;
  if not exists (select 1 from public.staff st where st.id = p_manager and st.store_id = v_staff.store_id and st.active
                 and st.role in ('manager', 'owner')) then
    return jsonb_build_object('ok', false, 'reason', 'not_manager');
  end if;
  select * into v_mgr from public.verify_pin(p_manager, p_pin);
  if not v_mgr.ok then return jsonb_build_object('ok', false, 'reason', v_mgr.reason); end if;
  insert into private.discount_approvals (store_id, manager_id, staff_id, user_id, kind, value, scope, expires_at)
  values (v_staff.store_id, p_manager, v_staff.staff_id, auth.uid(), p_kind, p_value, p_scope, now() + interval '10 minutes')
  returning id into v_id;
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'discount_approved', 'staff', p_manager::text,
          jsonb_build_object('approval_id', v_id, 'kind', p_kind, 'value', p_value, 'scope', p_scope));
  return jsonb_build_object('ok', true, 'approval_id', v_id);
end $$;

-- ===== 7. Grants =====
revoke all on function private.check_discount_value(text, int), private.check_discount_name(text), private.voucher_norm(text),
  private.voucher_uses(uuid), private.voucher_problem(public.vouchers), private.find_voucher(uuid, text) from public, anon, authenticated;
revoke all on function public.save_discount(uuid, uuid, text, text, int, text, boolean),
  public.save_voucher(uuid, uuid, text, text, int, int, date, boolean), public.voucher_code(uuid, uuid), public.list_vouchers(uuid),
  public.check_voucher(text, text), public.approve_discount(text, uuid, text, text, int, text) from public, anon;
grant execute on function public.save_discount(uuid, uuid, text, text, int, text, boolean),
  public.save_voucher(uuid, uuid, text, text, int, int, date, boolean), public.voucher_code(uuid, uuid), public.list_vouchers(uuid),
  public.check_voucher(text, text), public.approve_discount(text, uuid, text, text, int, text) to authenticated;

-- ===== 8. Orders with discounts =====
alter table public.sale_lines add column discount_ore int not null default 0 check (discount_ore >= 0);

-- The one discount rule (the till's src/discount.ts shows the same numbers on screen before paying):
-- item discounts first, each capped at what is left of its line; then order discounts in turn, each on what is left of the
-- order and shared over the lines in proportion, leftover øre to the lines with the largest remainder (first line on a tie).
-- p_groups: value of each top-level line with everything under it. p_discs: [{kind, value, line (1-based) | null}].
-- Returns {amounts: [per discount], per_line: [per top-level line]}.
create function private.discount_amounts(p_groups int[], p_discs jsonb) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare
  g int := coalesce(array_length(p_groups, 1), 0); taken int[] := array_fill(0, array[g]);
  amounts int[] := array_fill(0, array[greatest(jsonb_array_length(p_discs), 1)]);
  d jsonb; k int; i int; v_left int; v_amt int; v_base int; v_share int[]; v_rest bigint[]; v_over int;
begin
  for pass in 1..2 loop
    for k in 1..jsonb_array_length(p_discs) loop
      d := p_discs -> (k - 1);
      if pass = 1 and d->>'line' is not null then
        i := (d->>'line')::int;
        v_left := p_groups[i] - taken[i];
        v_amt := case when d->>'kind' = 'percent' then round(v_left * (d->>'value')::numeric / 100) else least((d->>'value')::int, v_left) end;
        taken[i] := taken[i] + v_amt; amounts[k] := v_amt;
      elsif pass = 2 and d->>'line' is null then
        v_base := 0;
        for i in 1..g loop v_base := v_base + p_groups[i] - taken[i]; end loop;
        if v_base = 0 then raise exception 'nothing left to discount'; end if;
        v_amt := case when d->>'kind' = 'percent' then round(v_base * (d->>'value')::numeric / 100) else least((d->>'value')::int, v_base) end;
        v_share := array_fill(0, array[g]); v_rest := array_fill(0::bigint, array[g]); v_over := v_amt;
        for i in 1..g loop
          v_share[i] := (v_amt::bigint * (p_groups[i] - taken[i]) / v_base)::int;
          v_rest[i] := v_amt::bigint * (p_groups[i] - taken[i]) % v_base;
          v_over := v_over - v_share[i];
        end loop;
        for i in select x.i from unnest(v_rest) with ordinality x(r, i) order by x.r desc, x.i limit v_over loop
          v_share[i] := v_share[i] + 1;
        end loop;
        for i in 1..g loop taken[i] := taken[i] + v_share[i]; end loop;
        amounts[k] := v_amt;
      end if;
    end loop;
  end loop;
  return jsonb_build_object('amounts', to_jsonb(amounts[1:jsonb_array_length(p_discs)]), 'per_line', to_jsonb(taken));
end $$;
revoke all on function private.discount_amounts(int[], jsonb) from public, anon, authenticated;

-- The hash now also covers discounts, added only when a sale has them, so every older sale keeps its hash.
create or replace function private.sale_hash(p_sale uuid, p_status text, p_finished timestamptz, p_seq bigint, p_prev text) returns text
language sql stable security definer set search_path = '' as $$
  select encode(extensions.digest(concat_ws('|',
    coalesce(p_prev, 'GENESIS'), p_seq, s.id, s.store_id, s.business_day, s.order_no, s.kind, coalesce(s.refers_to::text, '-'),
    s.staff_id, s.dine, p_status, s.total_ore, s.vat_rate, s.vat_ore,
    extract(epoch from s.created_at), extract(epoch from p_finished),
    (select coalesce(jsonb_agg(jsonb_build_object('n', l.line_no, 'p', l.parent_line_no, 't', l.line_type, 'i', l.item_id,
            'm', l.modifier_id, 's', l.slot_name, 'name', l.name, 'q', l.qty, 'u', l.unit_price_ore, 'tot', l.line_total_ore)
            || case when l.discount_ore > 0 then jsonb_build_object('d', l.discount_ore) else '{}'::jsonb end
            order by l.line_no), '[]'::jsonb) from public.sale_lines l where l.sale_id = s.id)::text,
    (select coalesce(jsonb_agg(jsonb_build_object('method', p.method, 'amount', p.amount_ore, 'tendered', p.tendered_ore,
            'change', p.change_ore, 'ref', p.external_ref) order by p.created_at, p.id), '[]'::jsonb)
       from public.payments p where p.sale_id = s.id)::text,
    (select jsonb_agg(jsonb_build_object('n', d.n, 'l', d.line_no, 'src', d.source, 'ref', d.ref_id, 'name', d.name, 'k', d.kind,
            'v', d.value, 'a', d.amount_ore, 'by', d.approved_by) order by d.n)
       from public.sale_discounts d where d.sale_id = s.id)::text
  ), 'sha256'), 'hex')
  from public.sales s where s.id = p_sale;
$$;

-- create_sale gains a list of discounts; the old three-argument version goes (calls with three arguments still work).
drop function public.create_sale(text, text, jsonb);
-- p_discounts: [{"source":"preset","discount_id":uuid,"line"?:n} | {"source":"custom","kind","value","reason","line"?:n,"approval_id"}
--               | {"source":"voucher","code"}], line = position of the item in p_lines (1 = first).
create function public.create_sale(p_token text, p_dine text, p_lines jsonb, p_discounts jsonb default '[]'::jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_staff record; v_store uuid; v_lines jsonb := '[]'::jsonb; v_line jsonb; v_item record; v_opt record; v_slot record;
  v_choice jsonb; v_extra jsonb; n int := 0; v_parent int; v_qty int; v_total int := 0; v_rate numeric; v_vat int;
  v_day date; v_no int; v_sale uuid; v_cnt int;
  v_top int[] := '{}'; v_d jsonb; v_disc jsonb := '[]'::jsonb; v_pre record; v_vch public.vouchers; v_prob text;
  v_seen_v uuid[] := '{}'; v_appr uuid[] := '{}'; v_aid uuid; v_mgr uuid; v_at int; v_reason text; v_ndisc int;
  v_disc_total int := 0; v_seen_p text[] := '{}';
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

  for v_line in select * from jsonb_array_elements(p_lines) loop
    v_qty := coalesce((v_line->>'qty')::int, 1);
    if v_qty < 1 or v_qty > 99 then raise exception 'quantity must be between 1 and 99'; end if;
    select mi.id, mi.name, mi.kind, mi.price_ore, mi.active into v_item
    from public.menu_items mi where mi.id = (v_line->>'item_id')::uuid and mi.store_id = v_store;
    if not found then raise exception 'an item in this order is no longer on the menu'; end if;
    if not v_item.active then raise exception '% is sold out', v_item.name; end if;

    n := n + 1; v_parent := n; v_top := v_top || n;
    v_lines := v_lines || jsonb_build_object('line_no', n, 'parent_line_no', null, 'line_type', v_item.kind, 'item_id', v_item.id,
      'name', v_item.name, 'qty', v_qty, 'unit_price_ore', v_item.price_ore, 'line_total_ore', v_item.price_ore * v_qty);

    if v_item.kind = 'item' then
      if jsonb_array_length(coalesce(v_line->'choices', '[]'::jsonb)) > 0 then raise exception 'only meal deals have choices'; end if;
      v_extra := private.extras_lines(v_store, v_item.id, v_line->'extras', v_parent, n, v_qty);
      v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);
    else
      if jsonb_array_length(coalesce(v_line->'extras', '[]'::jsonb)) > 0 then raise exception 'extras go on the items inside a meal'; end if;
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
        v_extra := private.extras_lines(v_store, v_opt.id, v_choice->'extras', n, n, v_qty);
        v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);
      end loop;
    end if;
  end loop;

  -- Discounts: check each one, then let private.discount_amounts work out the money.
  for v_d in select * from jsonb_array_elements(p_discounts) loop
    v_at := (v_d->>'line')::int;
    if v_at is not null and (v_at < 1 or v_at > array_length(v_top, 1)) then raise exception 'choose the item for this discount'; end if;
    v_mgr := null; v_aid := null; v_reason := null;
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
      perform private.check_discount_value(v_d->>'kind', (v_d->>'value')::int);
      v_reason := btrim(coalesce(v_d->>'reason', ''));
      if char_length(v_reason) not between 3 and 100 then raise exception 'write why you give this discount'; end if;
      v_aid := (v_d->>'approval_id')::uuid;
      select a.manager_id into v_mgr from private.discount_approvals a
      where a.id = v_aid and a.store_id = v_store and a.staff_id = v_staff.staff_id and a.user_id = auth.uid()
        and a.kind = v_d->>'kind' and a.value = (v_d->>'value')::int and a.scope = case when v_at is null then 'order' else 'item' end
        and (a.used_sale is null or exists (select 1 from public.sales u where u.id = a.used_sale and u.status = 'cancelled'))
        and a.expires_at > now() and not (a.id = any(v_appr))
      for update;
      if v_mgr is null then raise exception 'a manager must approve a custom discount'; end if;
      v_appr := v_appr || v_aid;
      v_disc := v_disc || jsonb_build_object('source', 'custom', 'name', v_reason, 'kind', v_d->>'kind',
        'value', (v_d->>'value')::int, 'line', v_at, 'approved_by', v_mgr);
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

  select coalesce(sum((l->>'line_total_ore')::int), 0) into v_total from jsonb_array_elements(v_lines) l;
  if jsonb_array_length(v_disc) > 0 then
    v_d := private.discount_amounts(
      (select array_agg((select coalesce(sum((l->>'line_total_ore')::int), 0)::int from jsonb_array_elements(v_lines) l
                         where (l->>'line_no')::int >= v_top[i] and (i = array_length(v_top, 1) or (l->>'line_no')::int < v_top[i + 1]))
                        order by i)::int[] from generate_subscripts(v_top, 1) i),
      v_disc);
    -- Each top-level line keeps its share, so a refund can give back exactly what was paid.
    select coalesce(jsonb_agg(case when l->>'parent_line_no' is null
             then l || jsonb_build_object('discount_ore', (v_d->'per_line'->>(array_position(v_top, (l->>'line_no')::int) - 1))::int)
             else l end order by (l->>'line_no')::int), '[]'::jsonb)
      into v_lines from jsonb_array_elements(v_lines) l;
    v_disc_total := (select sum(x::int) from jsonb_array_elements_text(v_d->'per_line') x);
  end if;
  v_total := v_total - v_disc_total;
  select s.tax_rate into v_rate from public.settings s where s.store_id = v_store;
  v_rate := coalesce(v_rate, 0);
  v_vat := round(v_total * v_rate / (100 + v_rate));
  v_day := private.business_day_at(v_store, now());

  insert into public.order_counters (store_id, business_day, last_no) values (v_store, v_day, 1)
  on conflict (store_id, business_day) do update set last_no = public.order_counters.last_no + 1
  returning last_no into v_no;

  insert into public.sales (store_id, business_day, order_no, staff_id, user_id, dine, total_ore, vat_rate, vat_ore)
  values (v_store, v_day, v_no, v_staff.staff_id, auth.uid(), p_dine, v_total, v_rate, v_vat)
  returning id into v_sale;

  insert into public.sale_lines (sale_id, store_id, line_no, parent_line_no, line_type, item_id, modifier_id, slot_name, name, qty,
    unit_price_ore, line_total_ore, discount_ore)
  select v_sale, v_store, r.line_no, r.parent_line_no, r.line_type, r.item_id, r.modifier_id, r.slot_name, r.name, r.qty,
    r.unit_price_ore, r.line_total_ore, coalesce(r.discount_ore, 0)
  from jsonb_to_recordset(v_lines) as r(line_no int, parent_line_no int, line_type text, item_id uuid, modifier_id uuid,
    slot_name text, name text, qty int, unit_price_ore int, line_total_ore int, discount_ore int);

  insert into public.sale_discounts (sale_id, store_id, n, line_no, source, ref_id, name, kind, value, amount_ore, approved_by)
  select v_sale, v_store, k.i::int, v_top[(k.d->>'line')::int], k.d->>'source', (k.d->>'ref_id')::uuid, k.d->>'name', k.d->>'kind',
    (k.d->>'value')::int, (v_d->'amounts'->>(k.i::int - 1))::int, (k.d->>'approved_by')::uuid
  from jsonb_array_elements(v_disc) with ordinality k(d, i);
  update private.discount_approvals a set used_sale = v_sale where a.id = any(v_appr);

  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_store, v_staff.staff_id, 'sale_created', 'sale', v_sale::text, jsonb_build_object('order_no', v_no, 'total_ore', v_total, 'discount_ore', v_disc_total));
  return jsonb_build_object('sale_id', v_sale, 'order_no', v_no, 'total_ore', v_total, 'vat_ore', v_vat, 'business_day', v_day,
    'discount_ore', v_disc_total);
end $$;
revoke all on function public.create_sale(text, text, jsonb, jsonb) from public, anon;
grant execute on function public.create_sale(text, text, jsonb, jsonb) to authenticated;


-- ===== 9. Refunds give back what was actually paid =====
-- Same as before, plus: each refunded line returns its share of the order's discounts; refunds.lines records it.
create or replace function public.create_refund(p_token text, p_sale uuid, p_lines jsonb, p_reason text, p_method text,
                                     p_manager uuid, p_manager_pin text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_staff record; v_orig record; v_mgr record; v_req jsonb; v_line record; v_done int; v_qty int; v_seen int[] := '{}';
  v_out jsonb := '[]'::jsonb; v_map jsonb; n int := 0; d record; v_total int; v_vat int; v_day date; v_no int; v_refund uuid;
  v_card record; v_res record; v_card_left int; v_ext text; v_ddone int; v_share jsonb := '{}'::jsonb;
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
    select l.line_no, l.qty, l.discount_ore into v_line from public.sale_lines l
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
    -- This line's share of the discounts goes back with it: counted on everything refunded so far, so the
    -- refunds of a line always add up to exactly what was paid for it.
    v_share := v_share || jsonb_build_object(v_line.line_no::text,
      round(v_line.discount_ore * (v_done + v_qty)::numeric / v_line.qty)::int - v_ddone);
  end loop;

  if p_method = 'card' then
    select c.sumup_transaction_id, c.transaction_code, c.amount_ore into v_card from public.card_attempts c
    where c.sale_id = p_sale and c.status = 'successful';
    if not found or v_card.sumup_transaction_id is null then
      raise exception 'this order was not paid by card through the till, so the money can''t go back to a card; choose cash';
    end if;
    v_ext := v_card.transaction_code;
  end if;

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
        'discount_ore', case when d.parent_line_no is null then (v_share ->> d.line_no::text)::int else 0 end);
    end loop;
  end loop;

  select coalesce(sum((l ->> 'line_total_ore')::int - (l ->> 'discount_ore')::int), 0) into v_total from jsonb_array_elements(v_out) l;
  if v_total <= 0 and p_method = 'card' then raise exception 'there is no money to send back to the card'; end if;
  v_vat := round(v_total * v_orig.vat_rate / (100 + v_orig.vat_rate));

  if p_method = 'card' then
    select v_card.amount_ore - coalesce(sum(p.amount_ore), 0) into v_card_left
    from public.payments p join public.sales s on s.id = p.sale_id
    where s.refers_to = p_sale and s.kind = 'refund' and p.method = 'card';
    if v_total > v_card_left then raise exception 'that is more than is left on the card payment'; end if;
  end if;

  v_day := private.business_day_at(v_staff.store_id, now());
  insert into public.order_counters (store_id, business_day, last_no) values (v_staff.store_id, v_day, 1)
  on conflict (store_id, business_day) do update set last_no = public.order_counters.last_no + 1
  returning last_no into v_no;

  insert into public.sales (store_id, business_day, order_no, kind, refers_to, staff_id, user_id, dine, total_ore, vat_rate, vat_ore)
  values (v_staff.store_id, v_day, v_no, 'refund', p_sale, v_staff.staff_id, auth.uid(), v_orig.dine, v_total, v_orig.vat_rate, v_vat)
  returning id into v_refund;
  insert into public.sale_lines (sale_id, store_id, line_no, parent_line_no, line_type, item_id, modifier_id, slot_name, name, qty,
    unit_price_ore, line_total_ore, discount_ore)
  select v_refund, v_staff.store_id, r.line_no, r.parent_line_no, r.line_type, r.item_id, r.modifier_id, r.slot_name, r.name, r.qty,
    r.unit_price_ore, r.line_total_ore, r.discount_ore
  from jsonb_to_recordset(v_out) as r(line_no int, parent_line_no int, line_type text, item_id uuid, modifier_id uuid,
    slot_name text, name text, qty int, unit_price_ore int, line_total_ore int, discount_ore int);
  insert into public.payments (sale_id, store_id, method, amount_ore, external_ref)
  values (v_refund, v_staff.store_id, p_method, v_total, v_ext);
  perform private.finish_sale(v_refund, 'paid');
  insert into public.refunds (sale_id, original_sale_id, store_id, reason, approved_by, lines)
  select v_refund, p_sale, v_staff.store_id, p_reason, p_manager,
         jsonb_agg(jsonb_build_object('line_no', (x ->> 'line_no')::int, 'qty', (x ->> 'qty')::int,
           'discount_ore', (v_share ->> (x ->> 'line_no'))::int)) from jsonb_array_elements(p_lines) x;
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'refund', 'sale', v_refund::text,
    jsonb_build_object('order_no', v_no, 'original_order_no', v_orig.order_no, 'original_business_day', v_orig.business_day,
      'total_ore', v_total, 'method', p_method, 'approved_by', p_manager, 'reason', p_reason));

  -- Last step, so that if SumUp says no, nothing above is kept.
  if p_method = 'card' then
    if v_card.sumup_transaction_id !~ '^[A-Za-z0-9-]{1,64}$' then raise exception 'unexpected SumUp payment id'; end if;
    select * into v_res from private.sumup('POST', '/v0.1/me/refund/' || v_card.sumup_transaction_id,
      jsonb_build_object('amount', round(v_total / 100.0, 2)));
    if v_res.status not between 200 and 299 then
      raise exception 'SumUp did not make the card refund, so nothing was recorded: %', private.sumup_reason(v_res.status, v_res.body);
    end if;
  end if;

  return jsonb_build_object('ok', true, 'refund_id', v_refund, 'order_no', v_no, 'total_ore', v_total);
end $$;

-- ===== 10. Reports: discounts given (paid sales) and discount amounts that went back with refunds =====
-- Item figures stay at menu prices; the discounts section shows what came off. net_ore is after discounts.
create or replace function private.period_report(p_store uuid, p_from bigint, p_to bigint) returns jsonb
language sql stable security definer set search_path = '' as $$
  with s as (
    select * from public.sales x where x.store_id = p_store and x.chain_seq between p_from and p_to
  ), paid as (
    select *, case when kind = 'refund' then -1 else 1 end as sign from s where status = 'paid'
  )
  select jsonb_build_object(
    'seq', jsonb_build_object('from', p_from, 'to', p_to),
    'sales', (select jsonb_build_object('count', count(*), 'total_ore', coalesce(sum(total_ore), 0), 'vat_ore', coalesce(sum(vat_ore), 0))
              from paid where kind = 'sale'),
    'refunds', (select jsonb_build_object('count', count(*), 'total_ore', coalesce(sum(total_ore), 0), 'vat_ore', coalesce(sum(vat_ore), 0))
                from paid where kind = 'refund'),
    'net_ore', (select coalesce(sum(sign * total_ore), 0) from paid),
    'vat', (select coalesce(jsonb_agg(v order by v ->> 'rate'), '[]'::jsonb) from (
              select jsonb_build_object('rate', vat_rate,
                'sales_vat_ore', coalesce(sum(vat_ore) filter (where kind = 'sale'), 0),
                'refund_vat_ore', coalesce(sum(vat_ore) filter (where kind = 'refund'), 0),
                'net_vat_ore', sum(sign * vat_ore),
                'net_ex_vat_ore', sum(sign * (total_ore - vat_ore))) v
              from paid group by vat_rate) q),
    'methods', (select jsonb_build_object(
                  'cash_in_ore', coalesce(sum(p.amount_ore) filter (where p.method = 'cash' and x.kind = 'sale'), 0),
                  'cash_out_ore', coalesce(sum(p.amount_ore) filter (where p.method = 'cash' and x.kind = 'refund'), 0),
                  'card_in_ore', coalesce(sum(p.amount_ore) filter (where p.method = 'card' and x.kind = 'sale'), 0),
                  'card_out_ore', coalesce(sum(p.amount_ore) filter (where p.method = 'card' and x.kind = 'refund'), 0))
                from paid x join public.payments p on p.sale_id = x.id),
    'dine', (select jsonb_build_object('eat_in_ore', coalesce(sum(sign * total_ore) filter (where dine = 'eat_in'), 0),
                                       'takeaway_ore', coalesce(sum(sign * total_ore) filter (where dine = 'takeaway'), 0)) from paid),
    'staff', (select coalesce(jsonb_agg(v order by v ->> 'name'), '[]'::jsonb) from (
                select jsonb_build_object('staff_id', st.id, 'name', st.display_name,
                  'sales_count', count(*) filter (where x.kind = 'sale'),
                  'sales_ore', coalesce(sum(x.total_ore) filter (where x.kind = 'sale'), 0),
                  'refunds_count', count(*) filter (where x.kind = 'refund'),
                  'refunds_ore', coalesce(sum(x.total_ore) filter (where x.kind = 'refund'), 0)) v
                from paid x join public.staff st on st.id = x.staff_id group by st.id, st.display_name) q),
    'items', (select coalesce(jsonb_agg(v order by (v ->> 'qty')::int desc, v ->> 'name', v ->> 'line_type'), '[]'::jsonb) from (
                select jsonb_build_object('name', l.name, 'line_type', l.line_type,
                  'qty', sum(x.sign * l.qty), 'amount_ore', sum(x.sign * l.line_total_ore)) v
                from paid x join public.sale_lines l on l.sale_id = x.id
                group by l.name, l.line_type
                having sum(x.sign * l.qty) <> 0 or sum(x.sign * l.line_total_ore) <> 0) q),
    'discounts', (select jsonb_build_object(
        'count', count(*), 'amount_ore', coalesce(sum(d.amount_ore), 0),
        'refunded_ore', (select coalesce(sum(l.discount_ore), 0) from paid x join public.sale_lines l on l.sale_id = x.id where x.kind = 'refund'),
        'by_name', (select coalesce(jsonb_agg(v order by v ->> 'source', v ->> 'name'), '[]'::jsonb) from (
            select jsonb_build_object('name', case when d2.source = 'custom' then 'Custom' else d2.name end, 'source', d2.source,
              'count', count(*), 'amount_ore', sum(d2.amount_ore)) v
            from paid x2 join public.sale_discounts d2 on d2.sale_id = x2.id
            group by d2.source, case when d2.source = 'custom' then 'Custom' else d2.name end) q),
        'by_staff', (select coalesce(jsonb_agg(v order by v ->> 'name'), '[]'::jsonb) from (
            select jsonb_build_object('staff_id', st.id, 'name', st.display_name, 'count', count(*), 'amount_ore', sum(d3.amount_ore)) v
            from paid x3 join public.sale_discounts d3 on d3.sale_id = x3.id join public.staff st on st.id = x3.staff_id
            group by st.id, st.display_name) q))
      from paid x join public.sale_discounts d on d.sale_id = x.id),
    'cancelled', (select jsonb_build_object('count', count(*), 'total_ore', coalesce(sum(total_ore), 0)) from s where status = 'cancelled'),
    'first', (select jsonb_build_object('business_day', business_day, 'order_no', order_no) from s order by chain_seq limit 1),
    'last', (select jsonb_build_object('business_day', business_day, 'order_no', order_no) from s order by chain_seq desc limit 1)
  );
$$;
