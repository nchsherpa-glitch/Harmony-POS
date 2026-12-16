-- Kitchen display: a prep target per shop (orders past it turn red), and the ingredients used today.

alter table public.settings add column kitchen_target_min int not null default 10
  check (kitchen_target_min between 1 and 120);

-- Today's counts for the kitchen: items sold (as before), the prep target, and the ingredients used.
-- Used = items and meal choices × their recipe, extras × their recipe, minus leave-outs ("No onion"),
-- refunds taken off; current recipes; only ingredients with more than 0 used.
create or replace function public.kitchen_today(p_token text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_staff record; v_day date;
begin
  select * into v_staff from private.session_staff(p_token);
  if not private.staff_can(v_staff.staff_id, 'kitchen') then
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

-- Change the shop's prep target (1–120 minutes). Needs the Kitchen tick; each change is logged.
create function public.set_kitchen_target(p_token text, p_minutes int) returns int
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_old int;
begin
  select * into v_staff from private.session_staff(p_token);
  if not private.staff_can(v_staff.staff_id, 'kitchen') then
    raise exception 'only a manager can use the kitchen screen' using errcode = '42501';
  end if;
  if p_minutes is null or p_minutes < 1 or p_minutes > 120 then
    raise exception 'the target must be 1 to 120 minutes';
  end if;
  insert into public.settings (store_id) values (v_staff.store_id) on conflict (store_id) do nothing;
  select st.kitchen_target_min into v_old from public.settings st where st.store_id = v_staff.store_id for update;
  if v_old = p_minutes then return p_minutes; end if;
  update public.settings set kitchen_target_min = p_minutes, updated_at = now() where store_id = v_staff.store_id;
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'kitchen_target', 'settings', v_staff.store_id::text,
          jsonb_build_object('from', v_old, 'to', p_minutes));
  return p_minutes;
end $$;

revoke all on function public.kitchen_today(text), public.set_kitchen_target(text, int) from public, anon;
grant execute on function public.kitchen_today(text), public.set_kitchen_target(text, int) to authenticated;
