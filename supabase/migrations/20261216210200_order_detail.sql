-- Roles, part 3: order details are read only through public.order_detail, which checks the person's role.
-- The till account can no longer read the order tables directly.

create function public.order_detail(p_store uuid, p_sale uuid, p_token text default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_staff record; v_sale public.sales; v_today date;
begin
  select * into v_sale from public.sales s where s.id = p_sale and s.store_id = p_store;
  if p_token is not null then
    select * into v_staff from private.session_staff(p_token);
    if v_staff.store_id <> p_store then raise exception 'not allowed' using errcode = '42501'; end if;
    if v_sale.id is null then raise exception 'order not found'; end if;
    v_today := private.business_day_at(p_store, now());
    if not (private.staff_can(v_staff.staff_id, 'orders_past')
            or (v_sale.business_day = v_today and (private.staff_can(v_staff.staff_id, 'orders_today')
                                                   or v_sale.staff_id = v_staff.staff_id))) then
      raise exception 'not allowed' using errcode = '42501';
    end if;
  else
    if not (private.can_manage(p_store, 'bo_history') or private.can_manage(p_store, 'bo_reports')) then
      raise exception 'not allowed' using errcode = '42501';
    end if;
    if v_sale.id is null then raise exception 'order not found'; end if;
  end if;

  return jsonb_build_object(
    'sale', jsonb_build_object('id', v_sale.id, 'order_no', v_sale.order_no, 'business_day', v_sale.business_day,
      'kind', v_sale.kind, 'refers_to', v_sale.refers_to, 'dine', v_sale.dine, 'status', v_sale.status,
      'total_ore', v_sale.total_ore, 'vat_rate', v_sale.vat_rate, 'vat_ore', v_sale.vat_ore,
      'created_at', v_sale.created_at, 'finished_at', v_sale.finished_at, 'staff_id', v_sale.staff_id),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'parent_line_no', l.parent_line_no,
        'line_type', l.line_type, 'slot_name', l.slot_name, 'name', l.name, 'qty', l.qty, 'unit_price_ore', l.unit_price_ore,
        'line_total_ore', l.line_total_ore, 'discount_ore', l.discount_ore) order by l.line_no), '[]'::jsonb)
      from public.sale_lines l where l.sale_id = p_sale),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('method', p.method, 'amount_ore', p.amount_ore,
        'tendered_ore', p.tendered_ore, 'change_ore', p.change_ore, 'external_ref', p.external_ref) order by p.created_at), '[]'::jsonb)
      from public.payments p where p.sale_id = p_sale),
    'discounts', (select coalesce(jsonb_agg(jsonb_build_object('n', d.n, 'line_no', d.line_no, 'source', d.source,
        'name', d.name, 'amount_ore', d.amount_ore) order by d.n), '[]'::jsonb)
      from public.sale_discounts d where d.sale_id = p_sale),
    -- Refunds made against this order, or (for a refund) its own record.
    'refunds', (select coalesce(jsonb_agg(jsonb_build_object('sale_id', r.sale_id, 'original_sale_id', r.original_sale_id,
        'reason', r.reason, 'approved_by', r.approved_by, 'lines', r.lines, 'created_at', r.created_at) order by r.created_at), '[]'::jsonb)
      from public.refunds r where r.original_sale_id = p_sale or r.sale_id = p_sale),
    -- Gift cards that paid: last 4 letters and what is on each now.
    'gift_cards', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'code_last4', g.code_last4,
        'balance_ore', (select coalesce(sum(m.amount_ore), 0) from public.gift_card_moves m where m.card_id = g.id))), '[]'::jsonb)
      from public.gift_cards g where g.id::text in (select p.external_ref from public.payments p
                                                    where p.sale_id = p_sale and p.method = 'giftcard')),
    -- Gift cards sold in this order (never the code); used = someone has paid with it.
    'sold_cards', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'code_last4', g.code_last4, 'sold_line_no', g.sold_line_no,
        'value_ore', g.value_ore, 'valid_until', g.valid_until,
        'used', exists (select 1 from public.gift_card_moves m where m.card_id = g.id and m.kind = 'redeem'))), '[]'::jsonb)
      from public.gift_cards g where g.sold_sale_id = p_sale and v_sale.kind = 'sale'),
    -- What earlier refunds of this order already put back on each gift card.
    'gift_returned', (select coalesce(jsonb_agg(jsonb_build_object('card_id', x.card_id, 'amount_ore', x.amount_ore)), '[]'::jsonb)
      from (select p.external_ref as card_id, sum(p.amount_ore)::int as amount_ore
            from public.payments p join public.refunds r on r.sale_id = p.sale_id
            where r.original_sale_id = p_sale and p.method = 'giftcard' group by p.external_ref) x));
end $$;
revoke all on function public.order_detail(uuid, uuid, text) from public, anon;
grant execute on function public.order_detail(uuid, uuid, text) to authenticated;

-- No more direct reads of the order tables (the database's own functions still read them).
drop policy sales_select on public.sales;
drop policy sale_lines_select on public.sale_lines;
drop policy payments_select on public.payments;
drop policy sale_discounts_select on public.sale_discounts;
drop policy refunds_select on public.refunds;
revoke select on table public.sales, public.sale_lines, public.payments, public.sale_discounts, public.refunds from authenticated;
