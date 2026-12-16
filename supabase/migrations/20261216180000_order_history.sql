-- Order history with profit for managers, the till's order list checked against the staff code (cashiers: today only),
-- and food cost hidden from everyone but the manager functions.

-- ===== 1. Food cost per sale line: no longer readable straight from the table =====
revoke select on table public.sale_lines from authenticated;
grant select (sale_id, store_id, line_no, parent_line_no, line_type, item_id, modifier_id, slot_name, name, qty,
  unit_price_ore, line_total_ore, discount_ore) on table public.sale_lines to authenticated;

-- ===== 2. The till's order list =====
-- One business day's orders and refunds (every status), newest first, with how each was paid. Cashiers: today only.
create function public.till_orders(p_token text, p_day date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_staff record;
begin
  select * into v_staff from private.session_staff(p_token);
  if p_day is null then raise exception 'choose a day'; end if;
  if v_staff.role = 'cashier' and p_day <> private.business_day_at(v_staff.store_id, now()) then
    raise exception 'only a manager can look at earlier days';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'order_no', x.order_no, 'business_day', x.business_day,
      'kind', x.kind, 'refers_to', x.refers_to, 'dine', x.dine, 'status', x.status, 'total_ore', x.total_ore,
      'created_at', x.created_at, 'finished_at', x.finished_at,
      'methods', (select coalesce(jsonb_agg(distinct p.method order by p.method), '[]'::jsonb) from public.payments p where p.sale_id = x.id))
    order by x.order_no desc), '[]'::jsonb)
    from public.sales x where x.store_id = v_staff.store_id and x.business_day = p_day);
end $$;

-- ===== 3. History for managers and the owner (back office unlocked) =====
create function public.order_history(p_store uuid, p_from date, p_to date, p_filters jsonb, p_page int) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare f jsonb := coalesce(p_filters, '{}'::jsonb); v_out jsonb;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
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
end $$;

-- Food cost of each line of one order (null = not recorded).
create function public.order_costs(p_store uuid, p_sale uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  if not exists (select 1 from public.sales x where x.id = p_sale and x.store_id = p_store) then raise exception 'order not found'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'cost_ore', l.cost_ore) order by l.line_no), '[]'::jsonb)
    from public.sale_lines l where l.sale_id = p_sale);
end $$;

revoke all on function public.till_orders(text, date), public.order_history(uuid, date, date, jsonb, int),
  public.order_costs(uuid, uuid) from public, anon;
grant execute on function public.till_orders(text, date), public.order_history(uuid, date, date, jsonb, int),
  public.order_costs(uuid, uuid) to authenticated;
