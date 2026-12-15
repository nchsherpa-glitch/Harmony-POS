-- Step 7: owner settings and the end-of-day (Z) report.
-- A Z report covers every finished sale since the previous Z (by chain number), is computed here (never by the app),
-- saved whole, numbered Z1, Z2 … per shop, chained by hash and never changed. The X report is the same figures, not saved.

-- ===== 1. Settings: more receipt details, and changes only through the owner's function =====
alter table public.settings
  add column address text check (address is null or length(address) <= 200),
  add column cvr text check (cvr is null or cvr ~ '^[0-9]{8}$'),
  add column phone text check (phone is null or length(phone) <= 30);
drop policy settings_insert on public.settings;
drop policy settings_update on public.settings;
revoke insert, update, delete on public.settings from authenticated;

-- ===== 2. Saved Z reports =====
create table public.z_reports (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  z_no int not null check (z_no >= 1),
  from_seq bigint not null,             -- chain numbers covered: from_seq .. to_seq (empty when to_seq < from_seq)
  to_seq bigint not null,
  period_start timestamptz not null,
  period_end timestamptz not null,
  closed_by uuid not null references public.staff(id),
  approved_by uuid not null references public.staff(id),
  opening_ore int not null,
  expected_ore int not null,
  counted_ore int not null,
  difference_ore int not null,          -- counted − expected (negative = short)
  reason text,
  to_bank_ore int not null,
  next_opening_ore int not null,        -- counted − to bank
  grand_sales_ore bigint not null,      -- since the till started
  grand_refunds_ore bigint not null,
  report jsonb not null,
  created_at timestamptz not null default now(),
  prev_hash text,
  hash text not null,
  unique (store_id, z_no)
);
alter table public.z_reports enable row level security;
revoke all on table public.z_reports from anon, authenticated;
grant select on table public.z_reports to authenticated;
create policy z_reports_select on public.z_reports for select to authenticated using (private.is_store_member(store_id));
create trigger z_reports_frozen before update or delete on public.z_reports for each row execute function private.frozen_guard();
create trigger z_reports_no_truncate before truncate on public.z_reports for each statement execute function private.frozen_guard();

-- ===== 3. The figures (one place, used by both X and Z) =====
create function private.period_report(p_store uuid, p_from bigint, p_to bigint) returns jsonb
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
    'cancelled', (select jsonb_build_object('count', count(*), 'total_ore', coalesce(sum(total_ore), 0)) from s where status = 'cancelled'),
    'first', (select jsonb_build_object('business_day', business_day, 'order_no', order_no) from s order by chain_seq limit 1),
    'last', (select jsonb_build_object('business_day', business_day, 'order_no', order_no) from s order by chain_seq desc limit 1)
  );
$$;

create function private.z_hash(z public.z_reports) returns text
language sql stable security definer set search_path = '' as $$
  select encode(extensions.digest(concat_ws('|',
    coalesce(z.prev_hash, 'GENESIS'), z.store_id, z.z_no, z.from_seq, z.to_seq,
    coalesce((select s.hash from public.sales s where s.store_id = z.store_id and s.chain_seq = z.to_seq), '-'),
    extract(epoch from z.period_start), extract(epoch from z.period_end), z.closed_by, z.approved_by,
    z.opening_ore, z.expected_ore, z.counted_ore, z.difference_ore, coalesce(z.reason, '-'), z.to_bank_ore, z.next_opening_ore,
    z.grand_sales_ore, z.grand_refunds_ore, z.report::text
  ), 'sha256'), 'hex');
$$;

-- Where the open period starts, and the cash it started with.
create function private.open_period(p_store uuid, out last_z public.z_reports, out from_seq bigint, out to_seq bigint)
language plpgsql stable security definer set search_path = '' as $$
begin
  select * into last_z from public.z_reports z where z.store_id = p_store order by z.z_no desc limit 1;
  from_seq := coalesce(last_z.to_seq, 0) + 1;
  select coalesce(max(s.chain_seq), from_seq - 1) into to_seq from public.sales s where s.store_id = p_store and s.chain_seq >= from_seq;
end $$;

create function private.pending_orders(p_store uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('sale_id', s.id, 'order_no', s.order_no, 'business_day', s.business_day,
    'total_ore', s.total_ore,
    'card_pending', exists (select 1 from public.card_attempts c where c.sale_id = s.id and c.status = 'pending'))
    order by s.created_at), '[]'::jsonb)
  from public.sales s where s.store_id = p_store and s.status = 'pending';
$$;

-- ===== 4. X report (preview, not saved) =====
create function public.x_report(p_token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_p record; v_rep jsonb; v_open int;
begin
  select * into v_staff from private.session_staff(p_token);
  select * into v_p from private.open_period(v_staff.store_id);
  v_rep := private.period_report(v_staff.store_id, v_p.from_seq, v_p.to_seq);
  v_open := (v_p.last_z).next_opening_ore;
  insert into public.audit_log (store_id, staff_id, action, entity, details)
  values (v_staff.store_id, v_staff.staff_id, 'x_report', 'z_report', jsonb_build_object('net_ore', v_rep -> 'net_ore'));
  return jsonb_build_object(
    'report', v_rep,
    'pending', private.pending_orders(v_staff.store_id),
    'last_z_no', (v_p.last_z).z_no,
    'period_start', coalesce((v_p.last_z).period_end,
      (select min(s.finished_at) from public.sales s where s.store_id = v_staff.store_id and s.chain_seq >= v_p.from_seq)),
    'opening_ore', v_open,
    'expected_ore', case when v_open is null then null
      else v_open + (v_rep #>> '{methods,cash_in_ore}')::int - (v_rep #>> '{methods,cash_out_ore}')::int end);
end $$;

-- ===== 5. Close day (Z report) =====
-- Returns {ok:false, reason:'invalid'|'locked'|'not_manager'} for a bad approval (the wrong PIN still counts),
-- otherwise {ok:true, z_id, z_no}.
create function public.close_day(p_token text, p_counted_ore int, p_to_bank_ore int, p_reason text,
                                 p_manager uuid, p_manager_pin text, p_starting_ore int) returns jsonb
language plpgsql security definer set search_path = '' as $$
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

  if not exists (select 1 from public.staff st where st.id = p_manager and st.store_id = v_staff.store_id and st.active
                 and st.role in ('manager', 'owner')) then
    return jsonb_build_object('ok', false, 'reason', 'not_manager');
  end if;
  select * into v_mgr from public.verify_pin(p_manager, p_manager_pin);
  if not v_mgr.ok then return jsonb_build_object('ok', false, 'reason', v_mgr.reason); end if;

  v_start := coalesce((v_p.last_z).period_end,
    (select min(s.created_at) from public.sales s where s.store_id = v_staff.store_id and s.chain_seq >= v_p.from_seq), v_now);
  v_no := coalesce((v_p.last_z).z_no, 0) + 1;
  v_z := row(gen_random_uuid(), v_staff.store_id, v_no, v_p.from_seq, v_p.to_seq, v_start, v_now, v_staff.staff_id, p_manager,
    v_open, v_expected, p_counted_ore, v_diff, p_reason, p_to_bank_ore, p_counted_ore - p_to_bank_ore,
    coalesce((v_p.last_z).grand_sales_ore, 0) + (v_rep #>> '{sales,total_ore}')::bigint,
    coalesce((v_p.last_z).grand_refunds_ore, 0) + (v_rep #>> '{refunds,total_ore}')::bigint,
    v_rep, v_now, (v_p.last_z).hash, null)::public.z_reports;
  v_z.hash := private.z_hash(v_z);
  insert into public.z_reports select (v_z).*;
  v_id := v_z.id;

  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'z_report', 'z_report', v_id::text,
    jsonb_build_object('z_no', v_no, 'net_ore', v_rep -> 'net_ore', 'counted_ore', p_counted_ore, 'difference_ore', v_diff,
      'to_bank_ore', p_to_bank_ore, 'approved_by', p_manager, 'reason', p_reason));
  return jsonb_build_object('ok', true, 'z_id', v_id, 'z_no', v_no);
end $$;

-- ===== 6. Reprint (logged) =====
create function public.z_reprinted(p_z uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare z record;
begin
  select r.id, r.store_id, r.z_no into z from public.z_reports r where r.id = p_z and private.is_store_member(r.store_id);
  if not found then raise exception 'Z report not found'; end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (z.store_id, 'z_reprint', 'z_report', z.id::text, jsonb_build_object('z_no', z.z_no));
end $$;

-- ===== 7. Owner settings =====
create function public.save_settings(p_store uuid, p_name text, p_address text, p_cvr text, p_phone text,
                                     p_header text, p_footer text, p_tax_rate numeric, p_day_close time) returns void
language plpgsql security definer set search_path = '' as $$
declare v_old record; v_name text; v_new jsonb; v_old_j jsonb; v_changes jsonb := '{}'::jsonb; k text; v_p record;
begin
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

-- ===== 8. Who may call what =====
revoke all on function private.period_report(uuid, bigint, bigint), private.z_hash(public.z_reports), private.open_period(uuid),
  private.pending_orders(uuid) from public, anon, authenticated;
revoke all on function public.x_report(text), public.close_day(text, int, int, text, uuid, text, int), public.z_reprinted(uuid),
  public.save_settings(uuid, text, text, text, text, text, text, numeric, time) from public, anon;
grant execute on function public.x_report(text), public.close_day(text, int, int, text, uuid, text, int), public.z_reprinted(uuid),
  public.save_settings(uuid, text, text, text, text, text, text, numeric, time) to authenticated;
