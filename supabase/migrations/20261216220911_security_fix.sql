-- Security fix (audit S2 and S4).
-- S2: Z reports can be read only with the back office opened by someone with the Reports tick. At the till, the person
--     who closed the day, or the manager who approved it, can still see that Z report for 1 hour (to print it).
-- S4: wrong gift card and voucher codes are counted per shop and till account, like wrong PIN codes (own counter):
--     5 wrong within 15 minutes pause lookups for 1, then 5, then 15 minutes. Only unknown codes count.

-- ===== S2: Z reports =====
drop policy z_reports_select on public.z_reports;
create policy z_reports_select on public.z_reports for select to authenticated using (private.can_manage(store_id, 'bo_reports'));

create function public.till_z_report(p_token text, p_z uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_staff record; z public.z_reports;
begin
  select * into v_staff from private.session_staff(p_token);
  select * into z from public.z_reports r where r.id = p_z and r.store_id = v_staff.store_id;
  if z.id is null or v_staff.staff_id not in (z.closed_by, coalesce(z.approved_by, z.closed_by))
     or z.created_at < now() - interval '1 hour' then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  return jsonb_build_object('id', z.id, 'z_no', z.z_no, 'from_seq', z.from_seq, 'to_seq', z.to_seq,
    'period_start', z.period_start, 'period_end', z.period_end, 'closed_by', z.closed_by, 'approved_by', z.approved_by,
    'opening_ore', z.opening_ore, 'expected_ore', z.expected_ore, 'counted_ore', z.counted_ore, 'difference_ore', z.difference_ore,
    'reason', z.reason, 'to_bank_ore', z.to_bank_ore, 'next_opening_ore', z.next_opening_ore, 'grand_sales_ore', z.grand_sales_ore,
    'grand_refunds_ore', z.grand_refunds_ore, 'report', z.report, 'created_at', z.created_at, 'hash', z.hash);
end $$;
revoke all on function public.till_z_report(text, uuid) from public, anon;
grant execute on function public.till_z_report(text, uuid) to authenticated;

-- ===== S4: wrong gift card / voucher codes =====
create table private.lookup_throttle (
  store_id uuid not null references public.stores(id) on delete cascade,
  user_id uuid not null,
  fails int not null default 0,
  strikes int not null default 0,
  paused_until timestamptz,
  last_failed_at timestamptz,
  primary key (store_id, user_id)
);
revoke all on private.lookup_throttle from public, anon, authenticated;

-- Refuses while this till's gift card and voucher lookups are paused.
create function private.lookup_check(p_store uuid) returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if exists (select 1 from private.lookup_throttle c
             where c.store_id = p_store and c.user_id = auth.uid() and c.paused_until > now()) then
    raise exception 'too many wrong codes; wait a minute and try again';
  end if;
end $$;

-- Counts one unknown gift card or voucher code for this till; pauses lookups at the 5th.
create function private.lookup_failed(p_store uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare th private.lookup_throttle%rowtype; v_min int;
begin
  insert into private.lookup_throttle (store_id, user_id) values (p_store, auth.uid()) on conflict do nothing;
  select * into th from private.lookup_throttle c where c.store_id = p_store and c.user_id = auth.uid() for update;
  if th.last_failed_at is null or th.last_failed_at < now() - interval '15 minutes' then th.fails := 0; end if;
  if th.last_failed_at is null or th.last_failed_at < now() - interval '1 hour' then th.strikes := 0; end if;
  th.fails := th.fails + 1;
  if th.fails >= 5 then
    th.fails := 0;
    th.strikes := th.strikes + 1;
    v_min := case th.strikes when 1 then 1 when 2 then 5 else 15 end;
    th.paused_until := now() + make_interval(mins => v_min);
    insert into public.audit_log (store_id, action, entity, details)
    values (p_store, 'code_lookups_paused', 'till', jsonb_build_object('minutes', v_min));
  end if;
  update private.lookup_throttle c set fails = th.fails, strikes = th.strikes, paused_until = th.paused_until, last_failed_at = now()
  where c.store_id = p_store and c.user_id = auth.uid();
end $$;
revoke all on function private.lookup_check(uuid), private.lookup_failed(uuid) from public, anon, authenticated;

create or replace function public.check_gift_card(p_token text, p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_staff record; c public.gift_cards; v_problem text;
begin
  select * into v_staff from private.session_staff(p_token);
  perform private.lookup_check(v_staff.store_id);
  c := private.find_gift_card(v_staff.store_id, p_code);
  if c.id is null then perform private.lookup_failed(v_staff.store_id); end if;
  v_problem := private.gift_card_problem(c);
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'gift_card_checked', 'gift_card', c.id::text,
          jsonb_build_object('ok', v_problem is null, 'reason', coalesce(v_problem, 'ok')));
  if v_problem is not null then return jsonb_build_object('ok', false, 'reason', v_problem); end if;
  return jsonb_build_object('ok', true, 'card_id', c.id, 'last4', c.code_last4, 'balance_ore', private.gift_card_balance(c.id),
    'valid_until', c.valid_until);
end $function$

;
create or replace function public.check_voucher(p_token text, p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_staff record; v public.vouchers; v_problem text;
begin
  select * into v_staff from private.session_staff(p_token);
  perform private.lookup_check(v_staff.store_id);
  v := private.find_voucher(v_staff.store_id, p_code);
  if v.id is null then perform private.lookup_failed(v_staff.store_id); end if;
  v_problem := case when v.id is null then 'unknown' else private.voucher_problem(v) end;
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'voucher_checked', 'voucher', v.id::text,
          jsonb_build_object('ok', v_problem is null, 'reason', coalesce(v_problem, 'ok')));
  if v_problem is not null then return jsonb_build_object('ok', false, 'reason', v_problem); end if;
  return jsonb_build_object('ok', true, 'voucher_id', v.id, 'name', v.name, 'kind', v.kind, 'value', v.value);
end $function$

;
create or replace function public.pay_giftcard(p_token text, p_sale uuid, p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_staff record; v_sale record; c public.gift_cards; v_problem text; v_due int; v_bal int; v_use int;
begin
  select * into v_staff from private.session_staff(p_token);
  perform private.lookup_check(v_staff.store_id);
  select s.id, s.store_id, s.status, s.total_ore, s.order_no into v_sale from public.sales s
  where s.id = p_sale and s.store_id = v_staff.store_id for update;
  if not found then raise exception 'order not found'; end if;
  if v_sale.status <> 'pending' then raise exception 'this order is already paid or cancelled'; end if;
  if exists (select 1 from public.card_attempts a where a.sale_id = p_sale and a.status = 'pending') then
    raise exception 'a card payment for this order is still waiting on the reader; cancel it on the till first';
  end if;
  if exists (select 1 from public.sale_lines l where l.sale_id = p_sale and l.line_type = 'giftcard') then
    raise exception 'a gift card can''t be paid with a gift card';
  end if;
  if private.still_to_pay(p_sale) <= 0 then raise exception 'there is nothing left to pay; take it as cash'; end if;
  c := private.find_gift_card(v_staff.store_id, p_code);
  if c.id is null then perform private.lookup_failed(v_staff.store_id); end if;
  if c.id is not null then
    perform 1 from public.gift_cards g where g.id = c.id for update;  -- one till at a time takes money from a card
    select * into c from public.gift_cards g where g.id = c.id;
  end if;
  if c.id is not null and exists (select 1 from public.payments p where p.sale_id = p_sale and p.method = 'giftcard' and p.external_ref = c.id::text) then
    v_problem := 'already_used';  -- checked first: a card used up on this order would otherwise read as empty
  else
    v_problem := private.gift_card_problem(c);
  end if;
  if v_problem is not null then
    insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
    values (v_staff.store_id, v_staff.staff_id, 'gift_card_refused', 'sale', p_sale::text, jsonb_build_object('reason', v_problem, 'card', c.id));
    return jsonb_build_object('ok', false, 'reason', v_problem);
  end if;
  if (select count(*) from public.payments p where p.sale_id = p_sale and p.method = 'giftcard') >= 5 then
    raise exception 'at most 5 gift card payments on one order';
  end if;
  v_due := private.still_to_pay(p_sale);
  v_bal := private.gift_card_balance(c.id);
  v_use := least(v_bal, v_due);
  insert into public.payments (sale_id, store_id, method, amount_ore, external_ref) values (p_sale, v_sale.store_id, 'giftcard', v_use, c.id::text);
  insert into public.gift_card_moves (card_id, store_id, sale_id, amount_ore, kind) values (c.id, v_sale.store_id, p_sale, -v_use, 'redeem');
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'gift_card_used', 'gift_card', c.id::text,
    jsonb_build_object('order_no', v_sale.order_no, 'sale', p_sale, 'amount_ore', v_use));
  if v_due - v_use = 0 then
    perform private.finish_sale(p_sale, 'paid');
    insert into public.kitchen_tickets (sale_id, store_id) values (p_sale, v_sale.store_id);
    insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
    values (v_sale.store_id, v_staff.staff_id, 'sale_paid', 'sale', p_sale::text,
      jsonb_build_object('order_no', v_sale.order_no, 'method', 'giftcard', 'total_ore', v_sale.total_ore));
  end if;
  return jsonb_build_object('ok', true, 'card_id', c.id, 'last4', c.code_last4, 'used_ore', v_use, 'balance_ore', v_bal - v_use,
    'still_to_pay_ore', v_due - v_use, 'paid', v_due - v_use = 0);
end $function$

;

-- (grants on the three lookups above are unchanged: create or replace keeps them)
