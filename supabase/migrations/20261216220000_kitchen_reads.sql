-- Since roles, the order tables are locked. The kitchen screen and the till's "unfinished card payment" warning
-- read what they need through these checked functions instead.

-- Orders in the kitchen ("new") or at the counter ("done"), paid since p_since, oldest first. Needs the Kitchen tick.
create function public.kitchen_orders(p_token text, p_since timestamptz) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_staff record;
begin
  select * into v_staff from private.session_staff(p_token);
  if not private.staff_can(v_staff.staff_id, 'kitchen') then
    raise exception 'only a manager can use the kitchen screen' using errcode = '42501';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('sale_id', k.sale_id, 'status', k.status, 'updated_at', k.updated_at,
      'order_no', s.order_no, 'dine', s.dine, 'paid_at', s.finished_at,
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'parent_line_no', l.parent_line_no,
                  'line_type', l.line_type, 'item_id', l.item_id, 'slot_name', l.slot_name, 'name', l.name, 'qty', l.qty)
                  order by l.line_no), '[]'::jsonb)
                from public.sale_lines l where l.sale_id = s.id))
    order by s.finished_at, s.order_no), '[]'::jsonb)
    from public.kitchen_tickets k join public.sales s on s.id = k.sale_id
    where k.store_id = v_staff.store_id and k.status in ('new', 'done') and s.finished_at >= p_since);
end $$;

-- Card payments started on this shop's tills whose result was never seen, with their order number.
create function public.open_card_attempts(p_store uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_store_member(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'sale_id', c.sale_id, 'amount_ore', c.amount_ore,
      'created_at', c.created_at, 'order_no', s.order_no) order by c.created_at), '[]'::jsonb)
    from public.card_attempts c join public.sales s on s.id = c.sale_id
    where c.store_id = p_store and c.status = 'pending');
end $$;

revoke all on function public.kitchen_orders(text, timestamptz), public.open_card_attempts(uuid) from public, anon;
grant execute on function public.kitchen_orders(text, timestamptz), public.open_card_attempts(uuid) to authenticated;
