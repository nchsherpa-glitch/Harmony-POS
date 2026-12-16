-- Online orders, step 1: the shop side.
-- 1. The "Online orders" tick, and the open / delayed / paused / closed status the kitchen controls (and the future app reads).
-- 2. Recording a paid online pickup order in the till's books (callable by no one yet: the app's door comes later).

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
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'parent_line_no', l.parent_line_no,
                  'line_type', l.line_type, 'item_id', l.item_id, 'slot_name', l.slot_name, 'name', l.name, 'qty', l.qty)
                  order by l.line_no), '[]'::jsonb)
                from public.sale_lines l where l.sale_id = s.id))
    order by s.finished_at, s.order_no), '[]'::jsonb)
    from public.kitchen_tickets k join public.sales s on s.id = k.sale_id
    where k.store_id = v_staff.store_id and k.status in ('new', 'done') and s.finished_at >= p_since);
end $$;
