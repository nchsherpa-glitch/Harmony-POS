-- Step 6: refunds. A paid sale is never changed: a refund is a NEW sale of kind 'refund' that points to the original
-- (refers_to), with its own number, lines, payment (money out), hash-chain entry and log line.
-- A manager or owner must approve with their PIN. Amounts always come from the original sale, never from the till.

-- ===== 1. Card refunds need SumUp's own id for the payment =====
alter table public.card_attempts add column sumup_transaction_id text;

-- Same as before, plus: remember SumUp's transaction id (needed to refund to the card).
create or replace function public.card_check(p_token text, p_attempt uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_staff record; a record; v_res record; tx jsonb; v_st text; v_amount int; v_code text; v_txid text; v_no int;
begin
  select * into v_staff from private.session_staff(p_token);
  select * into a from public.card_attempts c where c.id = p_attempt and c.store_id = v_staff.store_id for update;
  if not found then raise exception 'card payment not found'; end if;
  if a.status <> 'pending' then
    return jsonb_build_object('status', a.status, 'sale_id', a.sale_id, 'transaction_code', a.transaction_code);
  end if;
  if a.client_transaction_id !~ '^[A-Za-z0-9-]{1,64}$' then raise exception 'unexpected SumUp reference'; end if;

  select * into v_res from private.sumup('GET', '/v2.1/merchants/{mc}/transactions?client_transaction_id=' || a.client_transaction_id);

  if v_res.status = 404 then
    if a.cancel_requested_at is not null and a.cancel_requested_at < now() - interval '20 seconds' then
      update public.card_attempts set status = 'cancelled', failure_reason = 'cancelled before a card was used', finished_at = now() where id = a.id;
      return jsonb_build_object('status', 'cancelled', 'sale_id', a.sale_id);
    elsif a.created_at < now() - interval '5 minutes' then
      update public.card_attempts set status = 'failed', failure_reason = 'no card was presented in time', finished_at = now() where id = a.id;
      return jsonb_build_object('status', 'failed', 'sale_id', a.sale_id);
    end if;
    return jsonb_build_object('status', 'pending', 'sale_id', a.sale_id);
  end if;
  if v_res.status not between 200 and 299 then
    raise exception 'SumUp could not be asked about the payment right now: %', private.sumup_reason(v_res.status, v_res.body);
  end if;

  tx := case when jsonb_typeof(v_res.body) = 'array' then v_res.body -> 0 else v_res.body end;
  v_st := upper(coalesce(tx ->> 'status', 'PENDING'));
  v_code := tx ->> 'transaction_code';
  v_txid := tx ->> 'id';

  if v_st = 'SUCCESSFUL' then
    v_amount := round((tx ->> 'amount')::numeric * 100);
    if v_amount is distinct from a.amount_ore or upper(coalesce(tx ->> 'currency', '')) <> a.currency then
      update public.card_attempts set status = 'failed', transaction_code = v_code, sumup_transaction_id = v_txid, finished_at = now(),
        failure_reason = format('SumUp charged %s %s, but the order is %s', tx ->> 'amount', tx ->> 'currency', a.amount_ore / 100.0)
      where id = a.id;
      insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
      values (a.store_id, v_staff.staff_id, 'card_amount_mismatch', 'sale', a.sale_id::text,
        jsonb_build_object('attempt', a.id, 'transaction_code', v_code, 'charged', tx ->> 'amount', 'expected_ore', a.amount_ore));
      return jsonb_build_object('status', 'failed', 'sale_id', a.sale_id, 'mismatch', true);
    end if;
    insert into public.payments (sale_id, store_id, method, amount_ore, external_ref)
    values (a.sale_id, a.store_id, 'card', a.amount_ore, v_code);
    perform private.finish_sale(a.sale_id, 'paid');
    insert into public.kitchen_tickets (sale_id, store_id) values (a.sale_id, a.store_id);
    update public.card_attempts set status = 'successful', transaction_code = v_code, sumup_transaction_id = v_txid, finished_at = now()
    where id = a.id;
    select s.order_no into v_no from public.sales s where s.id = a.sale_id;
    insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
    values (a.store_id, v_staff.staff_id, 'sale_paid', 'sale', a.sale_id::text,
      jsonb_build_object('order_no', v_no, 'method', 'card', 'total_ore', a.amount_ore, 'transaction_code', v_code));
    return jsonb_build_object('status', 'successful', 'sale_id', a.sale_id, 'transaction_code', v_code);
  elsif v_st in ('FAILED', 'CANCELLED') then
    update public.card_attempts set status = case v_st when 'FAILED' then 'failed' else 'cancelled' end,
      transaction_code = v_code, sumup_transaction_id = v_txid, failure_reason = lower(v_st) || ' on the reader', finished_at = now()
    where id = a.id;
    return jsonb_build_object('status', case v_st when 'FAILED' then 'failed' else 'cancelled' end, 'sale_id', a.sale_id);
  end if;
  return jsonb_build_object('status', 'pending', 'sale_id', a.sale_id);
end $$;

-- ===== 2. Refund details (why, who approved, which lines) — never changed =====
create table public.refunds (
  sale_id uuid primary key references public.sales(id),          -- the refund sale
  original_sale_id uuid not null references public.sales(id),
  store_id uuid not null references public.stores(id),
  reason text not null,
  approved_by uuid not null references public.staff(id),
  lines jsonb not null,                                           -- [{line_no, qty}] of the ORIGINAL sale's top-level lines
  created_at timestamptz not null default now()
);
create index refunds_original_idx on public.refunds (original_sale_id);
alter table public.refunds enable row level security;
revoke all on table public.refunds from anon, authenticated;
grant select on table public.refunds to authenticated;
create policy refunds_select on public.refunds for select to authenticated using (private.is_store_member(store_id));
create trigger refunds_frozen before update or delete on public.refunds for each row execute function private.frozen_guard();
create trigger refunds_no_truncate before truncate on public.refunds for each statement execute function private.frozen_guard();

-- ===== 3. Making a refund =====
-- p_lines: [{"line_no": <top-level line of the original>, "qty": n}]. p_method: 'cash' (from the drawer) or 'card' (back to the
-- card through SumUp). Returns {ok:false, reason:'invalid'|'locked'|'not_manager'} for a bad approval (so wrong PINs still count
-- towards the lockout), otherwise {ok:true, refund_id, order_no, total_ore}.
create function public.create_refund(p_token text, p_sale uuid, p_lines jsonb, p_reason text, p_method text,
                                     p_manager uuid, p_manager_pin text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_staff record; v_orig record; v_mgr record; v_req jsonb; v_line record; v_done int; v_qty int; v_seen int[] := '{}';
  v_out jsonb := '[]'::jsonb; v_map jsonb; n int := 0; d record; v_total int; v_vat int; v_day date; v_no int; v_refund uuid;
  v_card record; v_res record; v_card_left int; v_ext text;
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
  if v_orig.kind <> 'sale' or v_orig.status <> 'paid' then raise exception 'only a paid sale can be refunded'; end if;

  -- What may still be refunded, per top-level line.
  for v_req in select * from jsonb_array_elements(p_lines) loop
    v_qty := (v_req ->> 'qty')::int;
    select l.line_no, l.qty into v_line from public.sale_lines l
    where l.sale_id = p_sale and l.line_no = (v_req ->> 'line_no')::int and l.parent_line_no is null;
    if not found then raise exception 'that item is not part of this order'; end if;
    if v_line.line_no = any(v_seen) then raise exception 'the same item was chosen twice'; end if;
    v_seen := v_seen || v_line.line_no;
    select coalesce(sum((x ->> 'qty')::int), 0) into v_done
    from public.refunds r, jsonb_array_elements(r.lines) x
    where r.original_sale_id = p_sale and (x ->> 'line_no')::int = v_line.line_no;
    if v_qty is null or v_qty < 1 or v_qty > v_line.qty - v_done then
      raise exception 'only % of that item can still be refunded', v_line.qty - v_done;
    end if;
  end loop;

  if p_method = 'card' then
    select c.sumup_transaction_id, c.transaction_code, c.amount_ore into v_card from public.card_attempts c
    where c.sale_id = p_sale and c.status = 'successful';
    if not found or v_card.sumup_transaction_id is null then
      raise exception 'this order was not paid by card through the till, so the money can''t go back to a card; choose cash';
    end if;
    v_ext := v_card.transaction_code;
  end if;

  -- Approval: a manager or owner of this store, with their PIN. A wrong PIN is answered, not raised, so it still counts.
  if not exists (select 1 from public.staff st where st.id = p_manager and st.store_id = v_staff.store_id and st.active
                 and st.role in ('manager', 'owner')) then
    return jsonb_build_object('ok', false, 'reason', 'not_manager');
  end if;
  select * into v_mgr from public.verify_pin(p_manager, p_manager_pin);
  if not v_mgr.ok then return jsonb_build_object('ok', false, 'reason', v_mgr.reason); end if;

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
        'qty', v_qty, 'unit_price_ore', d.unit_price_ore, 'line_total_ore', d.unit_price_ore * v_qty);
    end loop;
  end loop;

  select coalesce(sum((l ->> 'line_total_ore')::int), 0) into v_total from jsonb_array_elements(v_out) l;
  if v_total <= 0 and p_method = 'card' then raise exception 'there is no money to send back to the card'; end if;
  v_vat := round(v_total * v_orig.vat_rate / (100 + v_orig.vat_rate));

  if p_method = 'card' then
    select v_card.amount_ore - coalesce(sum(p.amount_ore), 0) into v_card_left
    from public.payments p join public.sales s on s.id = p.sale_id
    where s.refers_to = p_sale and s.kind = 'refund' and p.method = 'card';
    if v_total > v_card_left then raise exception 'that is more than is left on the card payment'; end if;
  end if;

  v_day := private.business_day_at(v_staff.store_id, now());
  insert into public.order_counters (store_id, business_day, last_no) values (v_staff.store_id, v_day, 1)
  on conflict (store_id, business_day) do update set last_no = public.order_counters.last_no + 1
  returning last_no into v_no;

  insert into public.sales (store_id, business_day, order_no, kind, refers_to, staff_id, user_id, dine, total_ore, vat_rate, vat_ore)
  values (v_staff.store_id, v_day, v_no, 'refund', p_sale, v_staff.staff_id, auth.uid(), v_orig.dine, v_total, v_orig.vat_rate, v_vat)
  returning id into v_refund;
  insert into public.sale_lines (sale_id, store_id, line_no, parent_line_no, line_type, item_id, modifier_id, slot_name, name, qty,
    unit_price_ore, line_total_ore)
  select v_refund, v_staff.store_id, r.line_no, r.parent_line_no, r.line_type, r.item_id, r.modifier_id, r.slot_name, r.name, r.qty,
    r.unit_price_ore, r.line_total_ore
  from jsonb_to_recordset(v_out) as r(line_no int, parent_line_no int, line_type text, item_id uuid, modifier_id uuid,
    slot_name text, name text, qty int, unit_price_ore int, line_total_ore int);
  insert into public.payments (sale_id, store_id, method, amount_ore, external_ref)
  values (v_refund, v_staff.store_id, p_method, v_total, v_ext);
  perform private.finish_sale(v_refund, 'paid');
  insert into public.refunds (sale_id, original_sale_id, store_id, reason, approved_by, lines)
  select v_refund, p_sale, v_staff.store_id, p_reason, p_manager,
         jsonb_agg(jsonb_build_object('line_no', (x ->> 'line_no')::int, 'qty', (x ->> 'qty')::int)) from jsonb_array_elements(p_lines) x;
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'refund', 'sale', v_refund::text,
    jsonb_build_object('order_no', v_no, 'original_order_no', v_orig.order_no, 'original_business_day', v_orig.business_day,
      'total_ore', v_total, 'method', p_method, 'approved_by', p_manager, 'reason', p_reason));

  -- Last step, so that if SumUp says no, nothing above is kept.
  if p_method = 'card' then
    if v_card.sumup_transaction_id !~ '^[A-Za-z0-9-]{1,64}$' then raise exception 'unexpected SumUp payment id'; end if;
    select * into v_res from private.sumup('POST', '/v0.1/me/refund/' || v_card.sumup_transaction_id,
      jsonb_build_object('amount', round(v_total / 100.0, 2)));
    if v_res.status not between 200 and 299 then
      raise exception 'SumUp did not make the card refund, so nothing was recorded: %', private.sumup_reason(v_res.status, v_res.body);
    end if;
  end if;

  return jsonb_build_object('ok', true, 'refund_id', v_refund, 'order_no', v_no, 'total_ore', v_total);
end $$;

revoke all on function public.create_refund(text, uuid, jsonb, text, text, uuid, text) from public, anon;
grant execute on function public.create_refund(text, uuid, jsonb, text, text, uuid, text) to authenticated;
