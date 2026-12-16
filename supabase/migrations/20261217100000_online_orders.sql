-- Online orders, step 1: the shop side.
-- 1. The "Online orders" tick, and the open / delayed / paused / closed status the kitchen controls (and the future app reads).
-- 2. Recording a paid online pickup order in the till's books (callable by no one yet: the app's door comes later).

-- ===== 2. Online orders in the till's books =====
-- An online order has no staff member or till account behind it; every till sale still must have both.
alter table public.sales
  add column channel text not null default 'till' check (channel in ('till','online')),
  add column customer_name text check (customer_name is null or char_length(customer_name) between 1 and 40),
  add column pickup_at timestamptz,
  alter column staff_id drop not null,
  alter column user_id drop not null,
  add constraint sales_staff_or_online check (channel = 'online' or (staff_id is not null and user_id is not null)),
  add constraint sales_online_fields check (channel = 'till' or (customer_name is not null and pickup_at is not null and kind = 'sale'));
alter table public.payments drop constraint payments_method_check,
  add constraint payments_method_check check (method in ('cash','card','giftcard','online'));
-- One online payment makes at most one order.
create unique index payments_online_ref_idx on public.payments (store_id, external_ref) where method = 'online';

-- The new columns are frozen like the rest of a sale.
create or replace function private.sales_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then raise exception 'sales can never be deleted'; end if;
  if old.status <> 'pending' then raise exception 'a finished sale can never be changed'; end if;
  if new.status not in ('paid','cancelled')
     or row(new.id, new.store_id, new.business_day, new.order_no, new.kind, new.refers_to, new.staff_id, new.user_id,
            new.dine, new.total_ore, new.vat_rate, new.vat_ore, new.created_at, new.channel, new.customer_name, new.pickup_at)
        is distinct from
        row(old.id, old.store_id, old.business_day, old.order_no, old.kind, old.refers_to, old.staff_id, old.user_id,
            old.dine, old.total_ore, old.vat_rate, old.vat_ore, old.created_at, old.channel, old.customer_name, old.pickup_at)
  then
    raise exception 'a pending sale can only be finished; nothing else about it may change';
  end if;
  return new;
end $$;

-- ===== 1. The tick =====
create or replace function private.perm_keys() returns text[]
language sql immutable set search_path = '' as $$
  select array['orders_today','orders_past','refund_self','approve','kitchen','bo_menu','bo_ingredients',
               'bo_discounts','bo_giftcards','bo_card','bo_reports','bo_history','bo_staff','online']::text[]
$$;

-- A new shop's Manager role starts without it: the owner hands it out.
create or replace function private.seed_roles(p_store uuid) returns void
language sql security definer set search_path = '' as $$
  insert into public.roles (store_id, name, kind, perms, sort) values
    (p_store, 'Owner', 'owner', private.perm_keys(), 0),
    (p_store, 'Manager', 'custom', array_remove(array_remove(private.perm_keys(), 'refund_self'), 'online'), 1),
    (p_store, 'Cashier', 'custom', array['orders_today'], 2)
  on conflict do nothing;
$$;

-- ===== 1. The online status =====
alter table public.settings
  add column online_mode text not null default 'open' check (online_mode in ('open','delayed','paused','closed')),
  add column online_delay_min int not null default 0 check (online_delay_min in (0, 15, 30, 45)),
  add column online_paused_until timestamptz,
  add column online_closed_day date,
  add column online_slot_max int not null default 3 check (online_slot_max between 1 and 20);

-- What online customers get right now. A pause that ran out, or a close from an earlier business day, reads as open.
-- earliest_pickup = now + prep target + delay, rounded up to the next 5 minutes (only while orders are taken).
create function private.online_status(p_store uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare st record; v_state text; v_delay int := 0; v_until timestamptz;
begin
  select s.online_mode, s.online_delay_min, s.online_paused_until, s.online_closed_day, s.online_slot_max, s.kitchen_target_min
    into st from public.settings s where s.store_id = p_store;
  v_state := coalesce(st.online_mode, 'open');
  if v_state = 'paused' and (st.online_paused_until is null or st.online_paused_until <= now()) then v_state := 'open'; end if;
  if v_state = 'closed' and st.online_closed_day is distinct from private.business_day_at(p_store, now()) then v_state := 'open'; end if;
  if v_state = 'delayed' then v_delay := st.online_delay_min; end if;
  if v_state = 'paused' then v_until := st.online_paused_until; end if;
  return jsonb_build_object('state', v_state, 'delay_min', v_delay, 'reopens_at', v_until,
    'earliest_pickup', case when v_state in ('open', 'delayed') then
        to_timestamp(ceil(extract(epoch from now() + make_interval(mins => coalesce(st.kitchen_target_min, 10) + v_delay)) / 300) * 300)
      end,
    'slot_max', coalesce(st.online_slot_max, 3));
end $$;

-- Open, delay (15/30/45), pause (15/30/60) or close for today. Needs the Online orders tick; each change is logged.
create function public.set_online_status(p_token text, p_action text, p_minutes int) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_from text; v_to text;
begin
  select * into v_staff from private.session_staff(p_token);
  if not private.staff_can(v_staff.staff_id, 'online') then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_action = 'delay' and (p_minutes is null or p_minutes not in (15, 30, 45)) then raise exception 'choose 15, 30 or 45 minutes'; end if;
  if p_action = 'pause' and (p_minutes is null or p_minutes not in (15, 30, 60)) then raise exception 'choose 15, 30 or 60 minutes'; end if;
  if p_action is null or p_action not in ('open', 'delay', 'pause', 'close_today') then raise exception 'unknown online action'; end if;
  insert into public.settings (store_id) values (v_staff.store_id) on conflict (store_id) do nothing;
  perform 1 from public.settings s where s.store_id = v_staff.store_id for update;
  v_from := private.online_status(v_staff.store_id)->>'state';
  if p_action = 'open' and v_from = 'open' then return private.online_status(v_staff.store_id); end if;
  update public.settings s set
    online_mode = case p_action when 'open' then 'open' when 'delay' then 'delayed' when 'pause' then 'paused' else 'closed' end,
    online_delay_min = case when p_action = 'delay' then p_minutes else 0 end,
    online_paused_until = case when p_action = 'pause' then now() + make_interval(mins => p_minutes) end,
    online_closed_day = case when p_action = 'close_today' then private.business_day_at(v_staff.store_id, now()) end,
    updated_at = now()
  where s.store_id = v_staff.store_id;
  v_to := private.online_status(v_staff.store_id)->>'state';
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'online_status', 'settings', v_staff.store_id::text,
          jsonb_build_object('from', v_from, 'to', v_to, 'minutes', p_minutes));
  return private.online_status(v_staff.store_id);
end $$;

-- The most online orders per 15-minute pickup slot (1–20). Owner only, like the other shop settings; logged.
create function public.set_online_slot_max(p_store uuid, p_max int) returns int
language plpgsql security definer set search_path = '' as $$
declare v_old int;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  if not private.is_store_owner(p_store) then raise exception 'only the owner can change settings'; end if;
  if p_max is null or p_max < 1 or p_max > 20 then raise exception 'choose 1 to 20 orders'; end if;
  insert into public.settings (store_id) values (p_store) on conflict (store_id) do nothing;
  select s.online_slot_max into v_old from public.settings s where s.store_id = p_store for update;
  if v_old = p_max then return p_max; end if;
  update public.settings s set online_slot_max = p_max, updated_at = now() where s.store_id = p_store;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'online_slot_max', 'settings', p_store::text, jsonb_build_object('from', v_old, 'to', p_max));
  return p_max;
end $$;

revoke all on function private.online_status(uuid) from public, anon, authenticated;
revoke all on function public.set_online_status(text, text, int), public.set_online_slot_max(uuid, int) from public, anon;
grant execute on function public.set_online_status(text, text, int), public.set_online_slot_max(uuid, int) to authenticated;

-- ===== 1. The kitchen screen: Kitchen or Online orders tick; today's counts carry the online status =====
create or replace function public.kitchen_today(p_token text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_staff record; v_day date;
begin
  select * into v_staff from private.session_staff(p_token);
  if not (private.staff_can(v_staff.staff_id, 'kitchen') or private.staff_can(v_staff.staff_id, 'online')) then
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
    where q.qty > 0),
  'target_min', coalesce((select st.kitchen_target_min from public.settings st where st.store_id = v_staff.store_id), 10),
  'online', private.online_status(v_staff.store_id),
  'used', (
    with lines as (
      select case when s.kind = 'refund' then -1 else 1 end as sign, l.*
      from public.sales s join public.sale_lines l on l.sale_id = s.id
      where s.store_id = v_staff.store_id and s.business_day = v_day and s.status = 'paid'
    ), parts as (
      select r.ingredient_id, l.sign * l.qty * r.qty as qty
      from lines l join public.item_ingredients r on r.item_id = l.item_id
      where l.line_type in ('item', 'choice')
      union all
      select r.ingredient_id, l.sign * l.qty * r.qty
      from lines l join public.modifier_ingredients r on r.modifier_id = l.modifier_id
      where l.line_type = 'extra'
      union all
      select r.ingredient_id, -l.sign * l.qty * r.qty
      from lines l
      join lines p on p.sale_id = l.sale_id and p.line_no = l.parent_line_no
      join public.item_ingredients r on r.item_id = p.item_id
      join public.ingredients i on i.id = r.ingredient_id and lower(i.name) = lower(l.name)
      where l.line_type = 'remove'
    )
    select coalesce(jsonb_agg(jsonb_build_object('ingredient_id', i.id, 'name', i.name, 'unit', i.unit, 'qty', u.qty)
             order by lower(i.name), i.id), '[]'::jsonb)
    from (select ingredient_id, sum(qty) as qty from parts group by ingredient_id) u
    join public.ingredients i on i.id = u.ingredient_id
    where u.qty > 0));
end $$;

create or replace function public.kitchen_orders(p_token text, p_since timestamptz) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_staff record;
begin
  select * into v_staff from private.session_staff(p_token);
  if not (private.staff_can(v_staff.staff_id, 'kitchen') or private.staff_can(v_staff.staff_id, 'online')) then
    raise exception 'only a manager can use the kitchen screen' using errcode = '42501';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('sale_id', k.sale_id, 'status', k.status, 'updated_at', k.updated_at,
      'order_no', s.order_no, 'dine', s.dine, 'paid_at', s.finished_at,
      'channel', s.channel, 'customer_name', s.customer_name, 'pickup_at', s.pickup_at,
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'parent_line_no', l.parent_line_no,
                  'line_type', l.line_type, 'item_id', l.item_id, 'slot_name', l.slot_name, 'name', l.name, 'qty', l.qty)
                  order by l.line_no), '[]'::jsonb)
                from public.sale_lines l where l.sale_id = s.id))
    order by s.finished_at, s.order_no), '[]'::jsonb)
    from public.kitchen_tickets k join public.sales s on s.id = k.sale_id
    where k.store_id = v_staff.store_id and k.status in ('new', 'done') and s.finished_at >= p_since);
end $$;

-- ===== 2. Pricing shared by the till and online orders =====
-- One item or meal of an order, priced from the menu: its line plus its choices, extras and leave-outs, numbered from
-- p_start + 1. Shared by the till (create_sale) and online orders, so both price exactly alike.
create function private.price_food_line(p_store uuid, p_line jsonb, p_start int) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_lines jsonb := '[]'::jsonb; v_item record; v_opt record; v_slot record; v_choice jsonb; v_extra jsonb;
  n int := p_start; v_parent int; v_qty int; v_cnt int; v_choice_no int;
begin
  v_qty := coalesce((p_line->>'qty')::int, 1);
  if v_qty < 1 or v_qty > 99 then raise exception 'quantity must be between 1 and 99'; end if;
  select mi.id, mi.name, mi.kind, mi.price_ore, mi.active into v_item
  from public.menu_items mi where mi.id = (p_line->>'item_id')::uuid and mi.store_id = p_store;
  if not found then raise exception 'an item in this order is no longer on the menu'; end if;
  if not v_item.active then raise exception '% is sold out', v_item.name; end if;

  n := n + 1; v_parent := n;
  v_lines := v_lines || jsonb_build_object('line_no', n, 'parent_line_no', null, 'line_type', v_item.kind, 'item_id', v_item.id,
    'name', v_item.name, 'qty', v_qty, 'unit_price_ore', v_item.price_ore, 'line_total_ore', v_item.price_ore * v_qty);

  if v_item.kind = 'item' then
    if jsonb_array_length(coalesce(p_line->'choices', '[]'::jsonb)) > 0 then raise exception 'only meal deals have choices'; end if;
    v_extra := private.extras_lines(p_store, v_item.id, p_line->'extras', v_parent, n, v_qty);
    v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);
    v_extra := private.remove_lines(p_store, v_item.id, p_line->'remove', v_parent, n, v_qty);
    v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);
  else
    if jsonb_array_length(coalesce(p_line->'extras', '[]'::jsonb)) > 0 then raise exception 'extras go on the items inside a meal'; end if;
    if p_line->'remove' is not null and p_line->'remove' <> '[]'::jsonb then raise exception 'leave-outs go on the items inside a meal'; end if;
    select count(*) into v_cnt from public.meal_slots s where s.meal_item_id = v_item.id;
    if jsonb_array_length(coalesce(p_line->'choices', '[]'::jsonb)) <> v_cnt then
      raise exception 'please make one choice for every step of %', v_item.name;
    end if;
    for v_slot in select s.id, s.name from public.meal_slots s where s.meal_item_id = v_item.id order by s.sort loop
      v_choice := null;
      select c into v_choice from jsonb_array_elements(p_line->'choices') c where (c->>'slot_id')::uuid = v_slot.id;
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
      v_choice_no := n;
      v_extra := private.extras_lines(p_store, v_opt.id, v_choice->'extras', v_choice_no, n, v_qty);
      v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);
      v_extra := private.remove_lines(p_store, v_opt.id, v_choice->'remove', v_choice_no, n, v_qty);
      v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);
    end loop;
  end if;
  return v_lines;
end $$;
revoke all on function private.price_food_line(uuid, jsonb, int) from public, anon, authenticated;

create or replace function public.create_sale(p_token text, p_dine text, p_lines jsonb, p_discounts jsonb default '[]'::jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_staff record; v_store uuid; v_lines jsonb := '[]'::jsonb; v_line jsonb; v_item record; v_opt record; v_slot record;
  v_choice jsonb; v_extra jsonb; n int := 0; v_parent int; v_qty int; v_total int := 0; v_rate numeric; v_vat int;
  v_day date; v_no int; v_sale uuid; v_cnt int;
  v_top int[] := '{}'; v_d jsonb; v_disc jsonb := '[]'::jsonb; v_pre record; v_vch public.vouchers; v_prob text;
  v_seen_v uuid[] := '{}'; v_at int;
  v_disc_total int := 0; v_seen_p text[] := '{}';
  v_pos int[] := '{}'; v_all_top int[] := '{}'; v_cards jsonb := '[]'::jsonb; v_gift int := 0; v_gv int; v_gu date;
  v_raw text; v_card uuid; v_c jsonb; v_choice_no int;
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
  v_day := private.business_day_at(v_store, now());

  for v_line in select * from jsonb_array_elements(p_lines) loop
    -- A gift card: a line of its own, no moms, no discounts; its card is made below once the sale exists.
    if v_line ? 'giftcard' then
      v_gv := (v_line #>> '{giftcard,value_ore}')::int;
      if v_gv is null or v_gv < 100 or v_gv > 1000000 then raise exception 'a gift card value must be between 1 and 10.000 kr.'; end if;
      v_gu := coalesce(nullif(v_line #>> '{giftcard,valid_until}', '')::date, (v_day + interval '3 years')::date);
      if v_gu < v_day or v_gu > v_day + interval '10 years' then
        raise exception 'choose a valid-until date from today up to 10 years ahead';
      end if;
      n := n + 1; v_all_top := v_all_top || n; v_pos := v_pos || 0;
      v_lines := v_lines || jsonb_build_object('line_no', n, 'parent_line_no', null, 'line_type', 'giftcard', 'item_id', null,
        'name', 'Gift card', 'qty', 1, 'unit_price_ore', v_gv, 'line_total_ore', v_gv);
      v_cards := v_cards || jsonb_build_object('line_no', n, 'value_ore', v_gv, 'valid_until', v_gu);
      if jsonb_array_length(v_cards) > 5 then raise exception 'at most 5 gift cards on one order'; end if;
      continue;
    end if;
    v_extra := private.price_food_line(v_store, v_line, n);
    v_top := v_top || (n + 1); v_all_top := v_all_top || (n + 1); v_pos := v_pos || (n + 1);
    v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);
  end loop;

  -- Discounts: check each one, then let private.discount_amounts work out the money.
  for v_d in select * from jsonb_array_elements(p_discounts) loop
    -- 'line' is the item's position in p_lines (1 = first); from here on v_at counts food items only.
    v_at := (v_d->>'line')::int;
    if v_at is not null then
      if v_at < 1 or v_at > array_length(v_pos, 1) or v_pos[v_at] = 0 then raise exception 'choose the item for this discount'; end if;
      v_at := array_position(v_top, v_pos[v_at]);
    end if;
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
      raise exception 'only discounts set up in the back office can be used';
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

  -- Food and gift cards apart: discounts and moms are on the food only.
  select coalesce(sum((l->>'line_total_ore')::int) filter (where l->>'line_type' <> 'giftcard'), 0),
         coalesce(sum((l->>'line_total_ore')::int) filter (where l->>'line_type' = 'giftcard'), 0)
    into v_total, v_gift from jsonb_array_elements(v_lines) l;
  if jsonb_array_length(v_disc) > 0 then
    v_d := private.discount_amounts(
      (select array_agg((select coalesce(sum((l->>'line_total_ore')::int), 0)::int from jsonb_array_elements(v_lines) l
                         where (l->>'line_no')::int >= v_top[i]
                           and (l->>'line_no')::int < coalesce((select min(x) from unnest(v_all_top) x where x > v_top[i]), 2147483647))
                        order by i)::int[] from generate_subscripts(v_top, 1) i),
      v_disc);
    -- Each top-level line keeps its share, so a refund can give back exactly what was paid.
    select coalesce(jsonb_agg(case when l->>'parent_line_no' is null and l->>'line_type' <> 'giftcard'
             then l || jsonb_build_object('discount_ore', (v_d->'per_line'->>(array_position(v_top, (l->>'line_no')::int) - 1))::int)
             else l end order by (l->>'line_no')::int), '[]'::jsonb)
      into v_lines from jsonb_array_elements(v_lines) l;
    v_disc_total := (select sum(x::int) from jsonb_array_elements_text(v_d->'per_line') x);
  end if;
  v_total := v_total - v_disc_total;
  select s.tax_rate into v_rate from public.settings s where s.store_id = v_store;
  v_rate := coalesce(v_rate, 0);
  v_vat := round(v_total * v_rate / (100 + v_rate));
  v_total := v_total + v_gift;

  insert into public.order_counters (store_id, business_day, last_no) values (v_store, v_day, 1)
  on conflict (store_id, business_day) do update set last_no = public.order_counters.last_no + 1
  returning last_no into v_no;

  insert into public.sales (store_id, business_day, order_no, staff_id, user_id, dine, total_ore, vat_rate, vat_ore)
  values (v_store, v_day, v_no, v_staff.staff_id, auth.uid(), p_dine, v_total, v_rate, v_vat)
  returning id into v_sale;

  v_lines := private.with_costs(v_lines);
  insert into public.sale_lines (sale_id, store_id, line_no, parent_line_no, line_type, item_id, modifier_id, slot_name, name, qty,
    unit_price_ore, line_total_ore, discount_ore, cost_ore)
  select v_sale, v_store, r.line_no, r.parent_line_no, r.line_type, r.item_id, r.modifier_id, r.slot_name, r.name, r.qty,
    r.unit_price_ore, r.line_total_ore, coalesce(r.discount_ore, 0), r.cost_ore
  from jsonb_to_recordset(v_lines) as r(line_no int, parent_line_no int, line_type text, item_id uuid, modifier_id uuid,
    slot_name text, name text, qty int, unit_price_ore int, line_total_ore int, discount_ore int, cost_ore int);

  for v_c in select * from jsonb_array_elements(v_cards) loop
    v_raw := private.new_code8(v_store, 'giftcard:');
    insert into public.gift_cards (store_id, value_ore, valid_until, code_last4, sold_sale_id, sold_line_no)
    values (v_store, (v_c->>'value_ore')::int, (v_c->>'valid_until')::date, right(v_raw, 4), v_sale, (v_c->>'line_no')::int)
    returning id into v_card;
    insert into private.gift_card_codes (card_id, store_id, code, lookup)
    values (v_card, v_store, 'HGC-' || substr(v_raw, 1, 4) || '-' || substr(v_raw, 5, 4), private.code_fingerprint(v_store, 'giftcard:' || v_raw));
  end loop;

  insert into public.sale_discounts (sale_id, store_id, n, line_no, source, ref_id, name, kind, value, amount_ore, approved_by)
  select v_sale, v_store, k.i::int, v_top[(k.d->>'line')::int], k.d->>'source', (k.d->>'ref_id')::uuid, k.d->>'name', k.d->>'kind',
    (k.d->>'value')::int, (v_d->'amounts'->>(k.i::int - 1))::int, (k.d->>'approved_by')::uuid
  from jsonb_array_elements(v_disc) with ordinality k(d, i);

  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_store, v_staff.staff_id, 'sale_created', 'sale', v_sale::text, jsonb_build_object('order_no', v_no, 'total_ore', v_total, 'discount_ore', v_disc_total, 'gift_cards', jsonb_array_length(v_cards)));
  return jsonb_build_object('sale_id', v_sale, 'order_no', v_no, 'total_ore', v_total, 'vat_ore', v_vat, 'business_day', v_day,
    'discount_ore', v_disc_total);
end $$;

-- ===== 2. Recording a paid online order =====
-- Called by the app's door (built with the app, once the payment company is chosen) after the payment is confirmed.
-- Nobody may call it yet. p_order: {customer_name, pickup_at, lines (as create_sale), paid_ore, payment_ref}.
-- Prices come from the menu, never from the app; the paid amount must match them exactly.
create function private.record_online_order(p_store uuid, p_order jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_status jsonb; v_name text := btrim(coalesce(p_order->>'customer_name', '')); v_ref text := btrim(coalesce(p_order->>'payment_ref', ''));
  v_pickup timestamptz := (p_order->>'pickup_at')::timestamptz; v_paid int := (p_order->>'paid_ore')::int;
  v_lines jsonb := '[]'::jsonb; v_line jsonb; v_part jsonb; n int := 0; v_total int; v_rate numeric; v_vat int;
  v_day date; v_no int; v_sale uuid; v_slot timestamptz;
begin
  perform 1 from public.stores st where st.id = p_store for update;  -- one order at a time per shop: slots count right
  if not found then raise exception 'shop not found'; end if;
  v_status := private.online_status(p_store);
  if v_status->>'state' = 'paused' then raise exception 'online orders are paused'; end if;
  if v_status->>'state' = 'closed' then raise exception 'online orders are closed for today'; end if;

  if char_length(v_name) not between 1 and 40 then raise exception 'give a name of 1 to 40 characters'; end if;
  if char_length(v_ref) not between 1 and 100 then raise exception 'give the payment reference (1 to 100 characters)'; end if;
  if exists (select 1 from public.payments p where p.store_id = p_store and p.method = 'online' and p.external_ref = v_ref) then
    raise exception 'that payment was already used';
  end if;

  v_day := private.business_day_at(p_store, now());
  if v_pickup is null then raise exception 'choose a pickup time'; end if;
  if v_pickup < (v_status->>'earliest_pickup')::timestamptz then raise exception 'that pickup time is too early'; end if;
  if private.business_day_at(p_store, v_pickup) <> v_day then raise exception 'pickup must be today'; end if;
  v_slot := to_timestamp(floor(extract(epoch from v_pickup) / 900) * 900);
  if (select count(*) from public.sales x where x.store_id = p_store and x.channel = 'online' and x.status = 'paid'
      and x.pickup_at >= v_slot and x.pickup_at < v_slot + interval '15 minutes') >= (v_status->>'slot_max')::int then
    raise exception 'that pickup time is full';
  end if;

  if p_order->'lines' is null or jsonb_typeof(p_order->'lines') <> 'array' or jsonb_array_length(p_order->'lines') = 0 then
    raise exception 'the order is empty';
  end if;
  if jsonb_array_length(p_order->'lines') > 100 then raise exception 'too many lines in one order'; end if;
  for v_line in select * from jsonb_array_elements(p_order->'lines') loop
    if v_line ? 'giftcard' then raise exception 'gift cards can''t be bought online yet'; end if;
    v_part := private.price_food_line(p_store, v_line, n);
    v_lines := v_lines || v_part; n := n + jsonb_array_length(v_part);
  end loop;
  select coalesce(sum((l->>'line_total_ore')::int), 0) into v_total from jsonb_array_elements(v_lines) l;
  if v_paid is null or v_paid <> v_total then raise exception 'the paid amount does not match the menu prices'; end if;

  select s.tax_rate into v_rate from public.settings s where s.store_id = p_store;
  v_rate := coalesce(v_rate, 0);
  v_vat := round(v_total * v_rate / (100 + v_rate));
  insert into public.order_counters (store_id, business_day, last_no) values (p_store, v_day, 1)
  on conflict (store_id, business_day) do update set last_no = public.order_counters.last_no + 1
  returning last_no into v_no;
  insert into public.sales (store_id, business_day, order_no, staff_id, user_id, dine, total_ore, vat_rate, vat_ore,
                            channel, customer_name, pickup_at)
  values (p_store, v_day, v_no, null, null, 'takeaway', v_total, v_rate, v_vat, 'online', v_name, v_pickup)
  returning id into v_sale;
  v_lines := private.with_costs(v_lines);
  insert into public.sale_lines (sale_id, store_id, line_no, parent_line_no, line_type, item_id, modifier_id, slot_name, name, qty,
    unit_price_ore, line_total_ore, discount_ore, cost_ore)
  select v_sale, p_store, r.line_no, r.parent_line_no, r.line_type, r.item_id, r.modifier_id, r.slot_name, r.name, r.qty,
    r.unit_price_ore, r.line_total_ore, 0, r.cost_ore
  from jsonb_to_recordset(v_lines) as r(line_no int, parent_line_no int, line_type text, item_id uuid, modifier_id uuid,
    slot_name text, name text, qty int, unit_price_ore int, line_total_ore int, cost_ore int);
  insert into public.payments (sale_id, store_id, method, amount_ore, external_ref) values (v_sale, p_store, 'online', v_total, v_ref);
  perform private.finish_sale(v_sale, 'paid');
  insert into public.kitchen_tickets (sale_id, store_id) values (v_sale, p_store);
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'online_order', 'sale', v_sale::text,
          jsonb_build_object('order_no', v_no, 'total_ore', v_total, 'pickup_at', v_pickup));
  return jsonb_build_object('ok', true, 'sale_id', v_sale, 'order_no', v_no, 'pickup_at', v_pickup);
end $$;
revoke all on function private.record_online_order(uuid, jsonb) from public, anon, authenticated;

-- ===== 2. Readers: channel, customer name and pickup time; online money on its own report line =====
create or replace function public.till_orders(p_token text, p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_staff record;
begin
  select * into v_staff from private.session_staff(p_token);
  if p_day is null then raise exception 'choose a day'; end if;
  if p_day <> private.business_day_at(v_staff.store_id, now()) then
    if not private.staff_can(v_staff.staff_id, 'orders_past') then raise exception 'only a manager can look at earlier days'; end if;
  elsif not (private.staff_can(v_staff.staff_id, 'orders_today') or private.staff_can(v_staff.staff_id, 'orders_past')) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'order_no', x.order_no, 'business_day', x.business_day,
      'kind', x.kind, 'refers_to', x.refers_to, 'dine', x.dine, 'channel', x.channel, 'customer_name', x.customer_name, 'pickup_at', x.pickup_at, 'status', x.status, 'total_ore', x.total_ore,
      'created_at', x.created_at, 'finished_at', x.finished_at,
      'methods', (select coalesce(jsonb_agg(distinct p.method order by p.method), '[]'::jsonb) from public.payments p where p.sale_id = x.id))
    order by x.order_no desc), '[]'::jsonb)
    from public.sales x where x.store_id = v_staff.store_id and x.business_day = p_day);
end $function$;

create or replace function public.order_detail(p_store uuid, p_sale uuid, p_token text default null) returns jsonb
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
                                                   or coalesce(v_sale.staff_id = v_staff.staff_id, false)))) then  -- an online order has no staff member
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
      'created_at', v_sale.created_at, 'finished_at', v_sale.finished_at, 'staff_id', v_sale.staff_id,
      'channel', v_sale.channel, 'customer_name', v_sale.customer_name, 'pickup_at', v_sale.pickup_at),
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

create or replace function public.order_history(p_store uuid, p_from date, p_to date, p_filters jsonb, p_page integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare f jsonb := coalesce(p_filters, '{}'::jsonb); v_out jsonb;
begin
  if not private.can_manage(p_store, 'bo_history') then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_from is null or p_to is null then raise exception 'choose a start and an end date'; end if;
  if p_to < p_from then raise exception 'the end date is before the start date'; end if;
  if p_to - p_from > 365 then raise exception 'choose at most one year'; end if;
  if jsonb_typeof(f) <> 'object' then raise exception 'filters must be a set of choices'; end if;
  if f->>'method' is not null and f->>'method' not in ('cash','card','giftcard','online') then raise exception 'unknown payment method'; end if;
  if f->>'channel' is not null and f->>'channel' not in ('till','online') then raise exception 'choose till or online'; end if;
  if f->>'dine' is not null and f->>'dine' not in ('eat_in','takeaway') then raise exception 'choose eat in or takeaway'; end if;
  if f->>'kind' is not null and f->>'kind' not in ('sale','refund') then raise exception 'choose sales or refunds'; end if;
  if p_page is not null and p_page < 0 then raise exception 'unknown page'; end if;

  with h as materialized (
    select x.id, x.business_day, x.order_no, x.finished_at, x.kind, x.refers_to, x.staff_id, x.channel, x.customer_name,
      case when x.kind = 'refund' then -1 else 1 end as sign, x.total_ore,
      x.total_ore - x.vat_ore - coalesce((select sum(l.line_total_ore) from public.sale_lines l
                                          where l.sale_id = x.id and l.line_type = 'giftcard'), 0)::int as net_ex,
      coalesce((select sum(l.cost_ore) from public.sale_lines l where l.sale_id = x.id and l.cost_ore is not null), 0)::int as cost,
      (select count(*) from public.sale_lines l where l.sale_id = x.id and l.line_type in ('item','choice') and l.cost_ore is null)::int as missing
    from public.sales x
    where x.store_id = p_store and x.status = 'paid' and x.business_day between p_from and p_to
      and (f->>'staff_id' is null or x.staff_id = (f->>'staff_id')::uuid)
      and (f->>'dine' is null or x.dine = f->>'dine')
      and (f->>'channel' is null or x.channel = f->>'channel')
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
        'staff_name', st.display_name, 'channel', g.channel, 'customer_name', g.customer_name,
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
end $function$;

create or replace function private.period_report(p_store uuid, p_from bigint, p_to bigint) returns jsonb
language sql stable security definer set search_path = '' as $$
  with s as (
    select * from public.sales x where x.store_id = p_store and x.chain_seq between p_from and p_to
  ), paid as (
    select x.*, case when x.kind = 'refund' then -1 else 1 end as sign,
      x.total_ore - coalesce((select sum(l.line_total_ore) from public.sale_lines l where l.sale_id = x.id and l.line_type = 'giftcard'), 0)::int as food_ore
    from s x where x.status = 'paid'
  )
  select jsonb_build_object(
    'seq', jsonb_build_object('from', p_from, 'to', p_to),
    'sales', (select jsonb_build_object('count', count(*), 'total_ore', coalesce(sum(food_ore), 0), 'vat_ore', coalesce(sum(vat_ore), 0))
              from paid where kind = 'sale'),
    'refunds', (select jsonb_build_object('count', count(*), 'total_ore', coalesce(sum(food_ore), 0), 'vat_ore', coalesce(sum(vat_ore), 0))
                from paid where kind = 'refund'),
    'taken', (select jsonb_build_object('sales_ore', coalesce(sum(total_ore) filter (where kind = 'sale'), 0),
                                        'refunds_ore', coalesce(sum(total_ore) filter (where kind = 'refund'), 0)) from paid),
    'net_ore', (select coalesce(sum(sign * food_ore), 0) from paid),
    'vat', (select coalesce(jsonb_agg(v order by v ->> 'rate'), '[]'::jsonb) from (
              select jsonb_build_object('rate', vat_rate,
                'sales_vat_ore', coalesce(sum(vat_ore) filter (where kind = 'sale'), 0),
                'refund_vat_ore', coalesce(sum(vat_ore) filter (where kind = 'refund'), 0),
                'net_vat_ore', sum(sign * vat_ore),
                'net_ex_vat_ore', sum(sign * (food_ore - vat_ore))) v
              from paid group by vat_rate) q),
    'methods', (select jsonb_build_object(
                  'cash_in_ore', coalesce(sum(p.amount_ore) filter (where p.method = 'cash' and x.kind = 'sale'), 0),
                  'cash_out_ore', coalesce(sum(p.amount_ore) filter (where p.method = 'cash' and x.kind = 'refund'), 0),
                  'card_in_ore', coalesce(sum(p.amount_ore) filter (where p.method = 'card' and x.kind = 'sale'), 0),
                  'card_out_ore', coalesce(sum(p.amount_ore) filter (where p.method = 'card' and x.kind = 'refund'), 0),
                  'giftcard_in_ore', coalesce(sum(p.amount_ore) filter (where p.method = 'giftcard' and x.kind = 'sale'), 0),
                  'giftcard_out_ore', coalesce(sum(p.amount_ore) filter (where p.method = 'giftcard' and x.kind = 'refund'), 0),
                  'online_in_ore', coalesce(sum(p.amount_ore) filter (where p.method = 'online' and x.kind = 'sale'), 0),
                  'online_out_ore', coalesce(sum(p.amount_ore) filter (where p.method = 'online' and x.kind = 'refund'), 0))
                from paid x join public.payments p on p.sale_id = x.id),
    'dine', (select jsonb_build_object('eat_in_ore', coalesce(sum(sign * food_ore) filter (where dine = 'eat_in'), 0),
                                       'takeaway_ore', coalesce(sum(sign * food_ore) filter (where dine = 'takeaway'), 0)) from paid),
    'staff', (select coalesce(jsonb_agg(v order by v ->> 'name'), '[]'::jsonb) from (
                select jsonb_build_object('staff_id', st.id, 'name', coalesce(st.display_name, 'Online orders'),
                  'sales_count', count(*) filter (where x.kind = 'sale'),
                  'sales_ore', coalesce(sum(x.food_ore) filter (where x.kind = 'sale'), 0),
                  'refunds_count', count(*) filter (where x.kind = 'refund'),
                  'refunds_ore', coalesce(sum(x.food_ore) filter (where x.kind = 'refund'), 0)) v
                from paid x left join public.staff st on st.id = x.staff_id group by st.id, st.display_name) q),
    'items', (select coalesce(jsonb_agg(v order by (v ->> 'qty')::int desc, v ->> 'name', v ->> 'line_type'), '[]'::jsonb) from (
                select jsonb_build_object('name', l.name, 'line_type', l.line_type,
                  'qty', sum(x.sign * l.qty), 'amount_ore', sum(x.sign * l.line_total_ore)) v
                from paid x join public.sale_lines l on l.sale_id = x.id
                where l.line_type not in ('giftcard','remove')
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
    'gift_cards', (select jsonb_build_object(
        'sold_count', count(*) filter (where x.kind = 'sale'),
        'sold_ore', coalesce(sum(l.line_total_ore) filter (where x.kind = 'sale'), 0),
        'refunded_count', count(*) filter (where x.kind = 'refund'),
        'refunded_ore', coalesce(sum(l.line_total_ore) filter (where x.kind = 'refund'), 0),
        'redeemed_ore', (select coalesce(sum(p.amount_ore), 0) from paid x2 join public.payments p on p.sale_id = x2.id
                         where p.method = 'giftcard' and x2.kind = 'sale'),
        'returned_ore', (select coalesce(sum(p.amount_ore), 0) from paid x2 join public.payments p on p.sale_id = x2.id
                         where p.method = 'giftcard' and x2.kind = 'refund'))
      from paid x join public.sale_lines l on l.sale_id = x.id where l.line_type = 'giftcard'),
    'cancelled', (select jsonb_build_object('count', count(*), 'total_ore', coalesce(sum(total_ore), 0)) from s where status = 'cancelled'),
    'first', (select jsonb_build_object('business_day', business_day, 'order_no', order_no) from s order by chain_seq limit 1),
    'last', (select jsonb_build_object('business_day', business_day, 'order_no', order_no) from s order by chain_seq desc limit 1)
  );
$$;

create or replace function public.create_refund(p_token text, p_sale uuid, p_lines jsonb, p_reason text, p_method text, p_manager uuid, p_manager_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_staff record; v_orig record; v_mgr record; v_req jsonb; v_line record; v_done int; v_qty int; v_seen int[] := '{}';
  v_out jsonb := '[]'::jsonb; v_map jsonb; n int := 0; d record; v_total int; v_vat int; v_day date; v_no int; v_refund uuid;
  v_card record; v_res record; v_card_left int; v_ext text; v_ddone int; v_share jsonb := '{}'::jsonb;
  v_gc_lines int[] := '{}'; v_gc record; v_food int; v_rest int; v_back jsonb := '[]'::jsonb; v_take int; v_left int; m record;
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
  if exists (select 1 from public.sales s where s.id = p_sale and s.channel = 'online') then
    raise exception 'Online orders are refunded through the app''s payment company — coming with the app.';
  end if;
  if v_orig.kind <> 'sale' or v_orig.status <> 'paid' then raise exception 'only a paid sale can be refunded'; end if;

  -- What may still be refunded, per top-level line.
  for v_req in select * from jsonb_array_elements(p_lines) loop
    v_qty := (v_req ->> 'qty')::int;
    select l.line_no, l.qty, l.discount_ore, l.line_type into v_line from public.sale_lines l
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
    -- A sold gift card goes back only while nobody has paid with it; it is then switched off.
    if v_line.line_type = 'giftcard' then
      select g.id into v_gc from public.gift_cards g where g.sold_sale_id = p_sale and g.sold_line_no = v_line.line_no for update;
      if exists (select 1 from public.gift_card_moves mv where mv.card_id = v_gc.id and mv.kind = 'redeem') then
        raise exception 'that gift card has already been used, so it can''t be refunded';
      end if;
      v_gc_lines := v_gc_lines || v_line.line_no;
    end if;
    -- This line's share of the discounts goes back with it: counted on everything refunded so far, so the
    -- refunds of a line always add up to exactly what was paid for it.
    v_share := v_share || jsonb_build_object(v_line.line_no::text,
      round(v_line.discount_ore * (v_done + v_qty)::numeric / v_line.qty)::int - v_ddone);
  end loop;


  -- Approval: a manager or owner of this store, with their PIN. A wrong PIN is answered, not raised, so it still counts.
  if p_manager is null and private.staff_can(v_staff.staff_id, 'refund_self') then
    p_manager := v_staff.staff_id;  -- refunds without a manager's PIN: the person approves their own refund
  else
    if not exists (select 1 from public.staff st where st.id = p_manager and st.store_id = v_staff.store_id
                   and private.staff_can(st.id, 'approve')) then
      return jsonb_build_object('ok', false, 'reason', 'not_manager');
    end if;
    select * into v_mgr from public.verify_pin(p_manager, p_manager_pin);
    if not v_mgr.ok then return jsonb_build_object('ok', false, 'reason', v_mgr.reason); end if;
  end if;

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
        'discount_ore', case when d.parent_line_no is null then (v_share ->> d.line_no::text)::int else 0 end,
        'cost_ore', case when d.cost_ore is null then null else round(d.cost_ore::numeric * v_qty / d.qty)::int end);
    end loop;
  end loop;

  select coalesce(sum((l ->> 'line_total_ore')::int - (l ->> 'discount_ore')::int), 0) into v_total from jsonb_array_elements(v_out) l;
  if v_total <= 0 and p_method = 'card' then raise exception 'there is no money to send back to the card'; end if;
  -- Gift card value bought is not food: no moms on it, and it never goes back onto a gift card.
  select coalesce(sum((l ->> 'line_total_ore')::int), 0) into v_food from jsonb_array_elements(v_out) l where l ->> 'line_type' = 'giftcard';
  v_food := v_total - v_food;
  v_vat := round(v_food * v_orig.vat_rate / (100 + v_orig.vat_rate));
  -- Food money goes back onto the gift cards that paid for it first, newest first, each up to what it paid and
  -- has not had back yet. Only the rest goes back by p_method.
  v_rest := v_total;
  for m in select mv.card_id, -mv.amount_ore as paid, g.code_last4 from public.gift_card_moves mv join public.gift_cards g on g.id = mv.card_id
           where mv.sale_id = p_sale and mv.kind = 'redeem' order by mv.seq desc loop
    exit when v_food <= 0;
    select m.paid - coalesce(sum(p.amount_ore), 0) into v_left from public.payments p join public.sales s on s.id = p.sale_id
    where s.refers_to = p_sale and s.kind = 'refund' and p.method = 'giftcard' and p.external_ref = m.card_id::text;
    v_take := least(v_left, v_food);
    continue when v_take <= 0;
    v_back := v_back || jsonb_build_object('card_id', m.card_id, 'last4', m.code_last4, 'amount_ore', v_take);
    v_food := v_food - v_take;
    v_rest := v_rest - v_take;
  end loop;

  if p_method = 'card' and v_rest > 0 then
    select c.sumup_transaction_id, c.transaction_code, c.amount_ore into v_card from public.card_attempts c
    where c.sale_id = p_sale and c.status = 'successful';
    if not found or v_card.sumup_transaction_id is null then
      raise exception 'this order was not paid by card through the till, so the money can''t go back to a card; choose cash';
    end if;
    v_ext := v_card.transaction_code;
    select v_card.amount_ore - coalesce(sum(p.amount_ore), 0) into v_card_left
    from public.payments p join public.sales s on s.id = p.sale_id
    where s.refers_to = p_sale and s.kind = 'refund' and p.method = 'card';
    if v_rest > v_card_left then raise exception 'that is more than is left on the card payment'; end if;
  end if;

  v_day := private.business_day_at(v_staff.store_id, now());
  insert into public.order_counters (store_id, business_day, last_no) values (v_staff.store_id, v_day, 1)
  on conflict (store_id, business_day) do update set last_no = public.order_counters.last_no + 1
  returning last_no into v_no;

  insert into public.sales (store_id, business_day, order_no, kind, refers_to, staff_id, user_id, dine, total_ore, vat_rate, vat_ore)
  values (v_staff.store_id, v_day, v_no, 'refund', p_sale, v_staff.staff_id, auth.uid(), v_orig.dine, v_total, v_orig.vat_rate, v_vat)
  returning id into v_refund;
  insert into public.sale_lines (sale_id, store_id, line_no, parent_line_no, line_type, item_id, modifier_id, slot_name, name, qty,
    unit_price_ore, line_total_ore, discount_ore, cost_ore)
  select v_refund, v_staff.store_id, r.line_no, r.parent_line_no, r.line_type, r.item_id, r.modifier_id, r.slot_name, r.name, r.qty,
    r.unit_price_ore, r.line_total_ore, r.discount_ore, r.cost_ore
  from jsonb_to_recordset(v_out) as r(line_no int, parent_line_no int, line_type text, item_id uuid, modifier_id uuid,
    slot_name text, name text, qty int, unit_price_ore int, line_total_ore int, discount_ore int, cost_ore int);
  insert into public.payments (sale_id, store_id, method, amount_ore, external_ref)
  select v_refund, v_staff.store_id, 'giftcard', (g ->> 'amount_ore')::int, g ->> 'card_id' from jsonb_array_elements(v_back) g;
  insert into public.gift_card_moves (card_id, store_id, sale_id, amount_ore, kind)
  select (g ->> 'card_id')::uuid, v_staff.store_id, v_refund, (g ->> 'amount_ore')::int, 'refund' from jsonb_array_elements(v_back) g;
  if v_rest > 0 or jsonb_array_length(v_back) = 0 then
    insert into public.payments (sale_id, store_id, method, amount_ore, external_ref)
    values (v_refund, v_staff.store_id, p_method, v_rest, v_ext);
    v_back := v_back || jsonb_build_object('method', p_method, 'amount_ore', v_rest);
  end if;
  -- Sold gift cards that came back: what is on them is taken off, and they are switched off.
  for v_gc in select g.id from public.gift_cards g where g.sold_sale_id = p_sale and g.sold_line_no = any(v_gc_lines) loop
    v_left := private.gift_card_balance(v_gc.id);
    if v_left <> 0 then
      insert into public.gift_card_moves (card_id, store_id, sale_id, amount_ore, kind) values (v_gc.id, v_staff.store_id, v_refund, -v_left, 'void');
    end if;
    update public.gift_cards set active = false where id = v_gc.id;
  end loop;
  perform private.finish_sale(v_refund, 'paid');
  insert into public.refunds (sale_id, original_sale_id, store_id, reason, approved_by, lines)
  select v_refund, p_sale, v_staff.store_id, p_reason, p_manager,
         jsonb_agg(jsonb_build_object('line_no', (x ->> 'line_no')::int, 'qty', (x ->> 'qty')::int,
           'discount_ore', (v_share ->> (x ->> 'line_no'))::int)) from jsonb_array_elements(p_lines) x;
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'refund', 'sale', v_refund::text,
    jsonb_build_object('order_no', v_no, 'original_order_no', v_orig.order_no, 'original_business_day', v_orig.business_day,
      'total_ore', v_total, 'method', p_method, 'to_gift_cards_ore', v_total - v_rest, 'approved_by', p_manager, 'reason', p_reason));

  -- Last step, so that if SumUp says no, nothing above is kept.
  if p_method = 'card' and v_rest > 0 then
    if v_card.sumup_transaction_id !~ '^[A-Za-z0-9-]{1,64}$' then raise exception 'unexpected SumUp payment id'; end if;
    select * into v_res from private.sumup('POST', '/v0.1/me/refund/' || v_card.sumup_transaction_id,
      jsonb_build_object('amount', round(v_rest / 100.0, 2)));
    if v_res.status not between 200 and 299 then
      raise exception 'SumUp did not make the card refund, so nothing was recorded: %', private.sumup_reason(v_res.status, v_res.body);
    end if;
  end if;

  return jsonb_build_object('ok', true, 'refund_id', v_refund, 'order_no', v_no, 'total_ore', v_total, 'back', v_back);
end $function$;
