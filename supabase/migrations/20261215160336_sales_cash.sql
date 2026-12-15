-- Step 3: staff sessions, permanent sales, order numbers, cash payments, kitchen tickets.
-- Legal-till rules: the app never writes these tables directly; finished sales, their lines and payments
-- can never be changed or deleted (triggers), and every finished sale is chained to the previous one by a hash.

-- ===== 0. Close a gap from step 1: only the system writes the activity log =====
revoke execute on function public.log_action(uuid, uuid, text, text, text, jsonb) from authenticated;

-- ===== 1. Danish defaults for the existing store (only where not set yet) =====
update public.settings set tax_rate = 25 where tax_rate = 0;
update public.settings set currency = 'DKK' where currency is null;
update public.settings set timezone = 'Europe/Copenhagen' where timezone is null;

-- ===== 2. Staff sessions: a correct PIN gives a short-lived ticket that sales must carry =====
create table public.staff_sessions (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  staff_id uuid not null references public.staff(id),
  user_id uuid not null,
  token_hash text not null unique,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  ended_at timestamptz
);
alter table public.staff_sessions enable row level security;
revoke all on table public.staff_sessions from anon, authenticated;

create function public.start_staff_session(p_staff uuid, p_pin text)
returns table (ok boolean, token text, member_id uuid, member_name text, member_role text, reason text)
language plpgsql security definer set search_path = '' as $$
declare v record; v_token text; v_store uuid;
begin
  select * into v from public.verify_pin(p_staff, p_pin);
  if not v.ok then
    return query select false, null::text, null::uuid, null::text, null::text, v.reason;
    return;
  end if;
  select st.store_id into v_store from public.staff st where st.id = p_staff;
  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  insert into public.staff_sessions (store_id, staff_id, user_id, token_hash, expires_at)
  values (v_store, p_staff, auth.uid(), encode(extensions.digest(v_token, 'sha256'), 'hex'), now() + interval '12 hours');
  return query select true, v_token, v.member_id, v.member_name, v.member_role, 'ok'::text;
end $$;

create function public.end_staff_session(p_token text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update public.staff_sessions set ended_at = now()
  where token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex') and user_id = auth.uid() and ended_at is null;
end $$;

-- Who is behind a ticket. Only works from the same signed-in account, before expiry, for an active staff member.
create function private.session_staff(p_token text, out staff_id uuid, out store_id uuid, out role text, out name text)
language plpgsql stable security definer set search_path = '' as $$
begin
  select s.staff_id, s.store_id, st.role, st.display_name into staff_id, store_id, role, name
  from public.staff_sessions s join public.staff st on st.id = s.staff_id
  where s.token_hash = encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex')
    and s.user_id = auth.uid() and s.ended_at is null and s.expires_at > now() and st.active
    and private.is_store_member(s.store_id);
  if staff_id is null then
    raise exception 'your PIN sign-in has expired; please enter your PIN again' using errcode = '42501';
  end if;
end $$;

-- ===== 3. Business day and order numbers =====
create function private.business_day_at(p_store uuid, p_at timestamptz) returns date
language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select ((p_at at time zone coalesce(s.timezone, 'Europe/Copenhagen')) - s.business_day_close)::date
     from public.settings s where s.store_id = p_store),
    ((p_at at time zone 'Europe/Copenhagen') - time '04:00')::date);
$$;

create table public.order_counters (
  store_id uuid not null references public.stores(id),
  business_day date not null,
  last_no int not null default 0,
  primary key (store_id, business_day)
);
alter table public.order_counters enable row level security;
revoke all on table public.order_counters from anon, authenticated;

-- ===== 4. Sales, lines, payments, kitchen tickets =====
create table public.sales (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  business_day date not null,
  order_no int not null,
  kind text not null default 'sale' check (kind in ('sale','refund')),
  refers_to uuid references public.sales(id),
  staff_id uuid not null references public.staff(id),
  user_id uuid not null,
  dine text not null check (dine in ('eat_in','takeaway')),
  status text not null default 'pending' check (status in ('pending','paid','cancelled')),
  total_ore int not null check (total_ore >= 0),
  vat_rate numeric(5,2) not null,
  vat_ore int not null check (vat_ore >= 0),
  created_at timestamptz not null default now(),
  finished_at timestamptz,
  chain_seq bigint,
  prev_hash text,
  hash text,
  unique (store_id, business_day, order_no),
  unique (store_id, chain_seq)
);
create index sales_store_day_idx on public.sales (store_id, business_day);

-- line_type: item | meal (top level), choice (a meal step's pick), extra (an add-on of its parent line)
create table public.sale_lines (
  sale_id uuid not null references public.sales(id),
  store_id uuid not null references public.stores(id),
  line_no int not null,
  parent_line_no int,
  line_type text not null check (line_type in ('item','meal','choice','extra')),
  item_id uuid references public.menu_items(id),
  modifier_id uuid references public.modifiers(id),
  slot_name text,
  name text not null,
  qty int not null check (qty between 1 and 99),
  unit_price_ore int not null check (unit_price_ore >= 0),
  line_total_ore int not null check (line_total_ore >= 0),
  primary key (sale_id, line_no)
);

create table public.payments (
  id uuid primary key default gen_random_uuid(),
  sale_id uuid not null references public.sales(id),
  store_id uuid not null references public.stores(id),
  method text not null check (method in ('cash','card')),
  amount_ore int not null check (amount_ore >= 0),
  tendered_ore int,
  change_ore int,
  external_ref text,
  created_at timestamptz not null default now()
);
create index payments_sale_idx on public.payments (sale_id);

-- Kept apart from sales so the kitchen can mark orders done without touching the sale itself.
create table public.kitchen_tickets (
  sale_id uuid primary key references public.sales(id),
  store_id uuid not null references public.stores(id),
  status text not null default 'new' check (status in ('new','done','collected')),
  updated_at timestamptz not null default now()
);

do $$
declare t text;
begin
  foreach t in array array['sales','sale_lines','payments','kitchen_tickets'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon, authenticated', t);
    execute format('grant select on table public.%I to authenticated', t);
    execute format('create policy %I on public.%I for select to authenticated using (private.is_store_member(store_id))',
                   t || '_select', t);
  end loop;
end $$;

-- ===== 5. Permanence: enforced for everyone, including the database's own functions =====
create function private.sales_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then raise exception 'sales can never be deleted'; end if;
  if old.status <> 'pending' then raise exception 'a finished sale can never be changed'; end if;
  if new.status not in ('paid','cancelled')
     or row(new.id, new.store_id, new.business_day, new.order_no, new.kind, new.refers_to, new.staff_id, new.user_id,
            new.dine, new.total_ore, new.vat_rate, new.vat_ore, new.created_at)
        is distinct from
        row(old.id, old.store_id, old.business_day, old.order_no, old.kind, old.refers_to, old.staff_id, old.user_id,
            old.dine, old.total_ore, old.vat_rate, old.vat_ore, old.created_at)
  then
    raise exception 'a pending sale can only be finished; nothing else about it may change';
  end if;
  return new;
end $$;
create trigger sales_guard before update or delete on public.sales for each row execute function private.sales_guard();

create function private.frozen_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception '% can never be changed or deleted', tg_table_name;
end $$;
create trigger sale_lines_frozen before update or delete on public.sale_lines for each row execute function private.frozen_guard();
create trigger payments_frozen before update or delete on public.payments for each row execute function private.frozen_guard();
create trigger sales_no_truncate before truncate on public.sales for each statement execute function private.frozen_guard();
create trigger sale_lines_no_truncate before truncate on public.sale_lines for each statement execute function private.frozen_guard();
create trigger payments_no_truncate before truncate on public.payments for each statement execute function private.frozen_guard();

create function private.pending_only_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if not exists (select 1 from public.sales s where s.id = new.sale_id and s.status = 'pending') then
    raise exception 'lines and payments can only be added to a sale that is not finished';
  end if;
  return new;
end $$;
create trigger sale_lines_pending before insert on public.sale_lines for each row execute function private.pending_only_guard();
create trigger payments_pending before insert on public.payments for each row execute function private.pending_only_guard();

-- ===== 6. Hash chain =====
create function private.sale_hash(p_sale uuid, p_status text, p_finished timestamptz, p_seq bigint, p_prev text) returns text
language sql stable security definer set search_path = '' as $$
  select encode(extensions.digest(concat_ws('|',
    coalesce(p_prev, 'GENESIS'), p_seq, s.id, s.store_id, s.business_day, s.order_no, s.kind, coalesce(s.refers_to::text, '-'),
    s.staff_id, s.dine, p_status, s.total_ore, s.vat_rate, s.vat_ore,
    extract(epoch from s.created_at), extract(epoch from p_finished),
    (select coalesce(jsonb_agg(jsonb_build_object('n', l.line_no, 'p', l.parent_line_no, 't', l.line_type, 'i', l.item_id,
            'm', l.modifier_id, 's', l.slot_name, 'name', l.name, 'q', l.qty, 'u', l.unit_price_ore, 'tot', l.line_total_ore)
            order by l.line_no), '[]'::jsonb) from public.sale_lines l where l.sale_id = s.id)::text,
    (select coalesce(jsonb_agg(jsonb_build_object('method', p.method, 'amount', p.amount_ore, 'tendered', p.tendered_ore,
            'change', p.change_ore, 'ref', p.external_ref) order by p.created_at, p.id), '[]'::jsonb)
       from public.payments p where p.sale_id = s.id)::text
  ), 'sha256'), 'hex')
  from public.sales s where s.id = p_sale;
$$;

create function private.finish_sale(p_sale uuid, p_status text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_store uuid; v_seq bigint; v_prev text; v_now timestamptz := now();
begin
  select s.store_id into v_store from public.sales s where s.id = p_sale;
  perform 1 from public.stores st where st.id = v_store for update;  -- one finisher at a time per store
  select s.chain_seq, s.hash into v_seq, v_prev from public.sales s
  where s.store_id = v_store and s.chain_seq is not null order by s.chain_seq desc limit 1;
  v_seq := coalesce(v_seq, 0) + 1;
  update public.sales s set status = p_status, finished_at = v_now, chain_seq = v_seq, prev_hash = v_prev,
    hash = private.sale_hash(p_sale, p_status, v_now, v_seq, v_prev)
  where s.id = p_sale;
end $$;

-- ===== 7. Building an order (prices always come from the menu, never from the till) =====
-- Returns the extra lines for one item as a jsonb array, checking every extra is on, belongs to this item, and group limits.
create function private.extras_lines(p_store uuid, p_item uuid, p_extras jsonb, p_parent int, p_start int, p_qty int) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_out jsonb := '[]'::jsonb; v_id uuid; m record; n int := p_start; v_seen uuid[] := '{}';
begin
  for v_id in select (e #>> '{}')::uuid from jsonb_array_elements(coalesce(p_extras, '[]'::jsonb)) e loop
    if v_id = any(v_seen) then raise exception 'the same extra was added twice'; end if;
    v_seen := v_seen || v_id;
    select md.id, md.name, md.price_ore, md.group_id into m
    from public.modifiers md
    join public.modifier_groups g on g.id = md.group_id and g.active
    join public.item_modifier_groups l on l.group_id = md.group_id and l.item_id = p_item
    where md.id = v_id and md.store_id = p_store and md.active;
    if not found then raise exception 'an extra in this order is not available for that item any more'; end if;
    n := n + 1;
    v_out := v_out || jsonb_build_object('line_no', n, 'parent_line_no', p_parent, 'line_type', 'extra', 'modifier_id', m.id,
      'name', m.name, 'qty', p_qty, 'unit_price_ore', m.price_ore, 'line_total_ore', m.price_ore * p_qty);
  end loop;
  if exists (
    select 1 from public.modifiers md join public.modifier_groups g on g.id = md.group_id
    where md.id = any(v_seen) and g.max_select is not null
    group by g.id, g.max_select having count(*) > g.max_select) then
    raise exception 'too many extras were picked from one group';
  end if;
  return v_out;
end $$;

-- p_lines: [{"item_id": uuid, "qty": int, "extras": [modifier_id], "choices": [{"slot_id": uuid, "item_id": uuid, "extras": [modifier_id]}]}]
create function public.create_sale(p_token text, p_dine text, p_lines jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_staff record; v_store uuid; v_lines jsonb := '[]'::jsonb; v_line jsonb; v_item record; v_opt record; v_slot record;
  v_choice jsonb; v_extra jsonb; n int := 0; v_parent int; v_qty int; v_total int := 0; v_rate numeric; v_vat int;
  v_day date; v_no int; v_sale uuid; v_cnt int;
begin
  select * into v_staff from private.session_staff(p_token);
  v_store := v_staff.store_id;
  if p_dine not in ('eat_in','takeaway') then raise exception 'choose eat in or takeaway'; end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'the order is empty';
  end if;
  if jsonb_array_length(p_lines) > 100 then raise exception 'too many lines in one order'; end if;

  for v_line in select * from jsonb_array_elements(p_lines) loop
    v_qty := coalesce((v_line->>'qty')::int, 1);
    if v_qty < 1 or v_qty > 99 then raise exception 'quantity must be between 1 and 99'; end if;
    select mi.id, mi.name, mi.kind, mi.price_ore, mi.active into v_item
    from public.menu_items mi where mi.id = (v_line->>'item_id')::uuid and mi.store_id = v_store;
    if not found then raise exception 'an item in this order is no longer on the menu'; end if;
    if not v_item.active then raise exception '% is sold out', v_item.name; end if;

    n := n + 1; v_parent := n;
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

  select coalesce(sum((l->>'line_total_ore')::int), 0) into v_total from jsonb_array_elements(v_lines) l;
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
    unit_price_ore, line_total_ore)
  select v_sale, v_store, r.line_no, r.parent_line_no, r.line_type, r.item_id, r.modifier_id, r.slot_name, r.name, r.qty,
    r.unit_price_ore, r.line_total_ore
  from jsonb_to_recordset(v_lines) as r(line_no int, parent_line_no int, line_type text, item_id uuid, modifier_id uuid,
    slot_name text, name text, qty int, unit_price_ore int, line_total_ore int);

  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_store, v_staff.staff_id, 'sale_created', 'sale', v_sale::text, jsonb_build_object('order_no', v_no, 'total_ore', v_total));
  return jsonb_build_object('sale_id', v_sale, 'order_no', v_no, 'total_ore', v_total, 'vat_ore', v_vat, 'business_day', v_day);
end $$;

create function public.pay_cash(p_token text, p_sale uuid, p_tendered_ore int) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_sale record; v_change int;
begin
  select * into v_staff from private.session_staff(p_token);
  select s.id, s.store_id, s.status, s.total_ore, s.order_no into v_sale from public.sales s
  where s.id = p_sale and s.store_id = v_staff.store_id for update;
  if not found then raise exception 'order not found'; end if;
  if v_sale.status <> 'pending' then raise exception 'this order is already paid or cancelled'; end if;
  if p_tendered_ore is null or p_tendered_ore < v_sale.total_ore then raise exception 'the cash given is less than the total'; end if;
  if p_tendered_ore > 10000000 then raise exception 'that cash amount is too large'; end if;
  v_change := p_tendered_ore - v_sale.total_ore;
  insert into public.payments (sale_id, store_id, method, amount_ore, tendered_ore, change_ore)
  values (p_sale, v_sale.store_id, 'cash', v_sale.total_ore, p_tendered_ore, v_change);
  perform private.finish_sale(p_sale, 'paid');
  insert into public.kitchen_tickets (sale_id, store_id) values (p_sale, v_sale.store_id);
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_sale.store_id, v_staff.staff_id, 'sale_paid', 'sale', p_sale::text,
    jsonb_build_object('order_no', v_sale.order_no, 'method', 'cash', 'total_ore', v_sale.total_ore));
  return jsonb_build_object('change_ore', v_change);
end $$;

create function public.cancel_sale(p_token text, p_sale uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_sale record;
begin
  select * into v_staff from private.session_staff(p_token);
  select s.id, s.store_id, s.status, s.order_no into v_sale from public.sales s
  where s.id = p_sale and s.store_id = v_staff.store_id for update;
  if not found then raise exception 'order not found'; end if;
  if v_sale.status <> 'pending' then raise exception 'only an unpaid order can be cancelled; paid orders need a refund'; end if;
  perform private.finish_sale(p_sale, 'cancelled');
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_sale.store_id, v_staff.staff_id, 'sale_cancelled', 'sale', p_sale::text, jsonb_build_object('order_no', v_sale.order_no));
end $$;

-- ===== 8. Who may call what =====
revoke all on function private.session_staff(text), private.business_day_at(uuid, timestamptz),
  private.sale_hash(uuid, text, timestamptz, bigint, text), private.finish_sale(uuid, text),
  private.extras_lines(uuid, uuid, jsonb, int, int, int), private.sales_guard(), private.frozen_guard(),
  private.pending_only_guard() from public, anon, authenticated;
revoke all on function public.start_staff_session(uuid, text), public.end_staff_session(text),
  public.create_sale(text, text, jsonb), public.pay_cash(text, uuid, int), public.cancel_sale(text, uuid) from public, anon;
grant execute on function public.start_staff_session(uuid, text), public.end_staff_session(text),
  public.create_sale(text, text, jsonb), public.pay_cash(text, uuid, int), public.cancel_sale(text, uuid) to authenticated;
