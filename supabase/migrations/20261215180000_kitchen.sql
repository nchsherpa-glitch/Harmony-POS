-- Step 4: kitchen screen.
-- The kitchen moves an order between "new", "done" (ready to collect) and "collected".
-- Only the kitchen ticket changes; the sale itself stays frozen.

create function public.set_ticket_status(p_token text, p_sale uuid, p_status text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_old text; v_no int;
begin
  select * into v_staff from private.session_staff(p_token);
  if p_status is null or p_status not in ('new','done','collected') then
    raise exception 'unknown kitchen status';
  end if;
  select k.status, s.order_no into v_old, v_no
  from public.kitchen_tickets k join public.sales s on s.id = k.sale_id
  where k.sale_id = p_sale and k.store_id = v_staff.store_id for update of k;
  if not found then raise exception 'order not found'; end if;
  if v_old = p_status then return; end if;
  update public.kitchen_tickets set status = p_status, updated_at = now() where sale_id = p_sale;
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'kitchen_status', 'sale', p_sale::text,
    jsonb_build_object('order_no', v_no, 'from', v_old, 'to', p_status));
end $$;

revoke all on function public.set_ticket_status(text, uuid, text) from public, anon;
grant execute on function public.set_ticket_status(text, uuid, text) to authenticated;

-- Live updates: the kitchen screen is told the moment a ticket appears or changes.
-- Realtime only sends a change to people who are allowed to read that row (store members).
alter publication supabase_realtime add table public.kitchen_tickets;
