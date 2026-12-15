-- Kitchen extras: what goes into each menu item (shown on kitchen tickets), and how many of each item were sold today.

-- ===== Ingredients =====
alter table public.menu_items add column ingredients text not null default '' check (char_length(ingredients) <= 300);

-- A manager types them in the back office; empty clears them.
create function public.set_item_ingredients(p_store uuid, p_item uuid, p_text text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_text text := btrim(coalesce(p_text, ''));
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  if char_length(v_text) > 300 then raise exception 'ingredients can be at most 300 letters'; end if;
  update public.menu_items set ingredients = v_text where id = p_item and store_id = p_store;
  if not found then raise exception 'menu item not found'; end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'item_ingredients', 'menu_item', p_item::text, jsonb_build_object('ingredients', v_text));
end $$;

-- ===== Sold today, for the kitchen screen =====
-- Paid sales of this business day, refunds taken off. Counts menu items (also those chosen inside a meal deal);
-- the meal deal itself and extras are not counted. Only quantities, no money.
create function public.kitchen_today(p_token text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_staff record; v_day date;
begin
  select * into v_staff from private.session_staff(p_token);
  if v_staff.role not in ('manager','owner') then
    raise exception 'only a manager can use the kitchen screen' using errcode = '42501';
  end if;
  v_day := private.business_day_at(v_staff.store_id, now());
  return jsonb_build_object('business_day', v_day, 'items', (
    select coalesce(jsonb_agg(jsonb_build_object('item_id', q.item_id, 'qty', q.qty) order by q.qty desc), '[]'::jsonb)
    from (select l.item_id, sum(case when s.kind = 'refund' then -l.qty else l.qty end)::int as qty
          from public.sales s join public.sale_lines l on l.sale_id = s.id
          where s.store_id = v_staff.store_id and s.business_day = v_day and s.status = 'paid'
            and l.line_type in ('item', 'choice') and l.item_id is not null
          group by l.item_id) q
    where q.qty > 0));
end $$;

revoke all on function public.set_item_ingredients(uuid, uuid, text), public.kitchen_today(text) from public, anon;
grant execute on function public.set_item_ingredients(uuid, uuid, text), public.kitchen_today(text) to authenticated;
