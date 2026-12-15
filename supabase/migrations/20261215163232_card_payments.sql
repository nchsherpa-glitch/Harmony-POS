-- Step 5: SumUp card payments (Solo reader through the SumUp Cloud API).
-- The SumUp key and merchant code live ONLY in the Supabase Vault (typed in by the owner in the dashboard).
-- The database itself talks to SumUp, so no app, no Git file and no service_role key ever holds the SumUp key.
-- A card payment only counts once SumUp itself confirms it for the exact amount.

-- ===== 1. Web requests from the database, locked down =====
-- It lives in its own schema that the app's roles cannot even look into ...
create schema if not exists private_net;
revoke all on schema private_net from public, anon, authenticated;
create extension if not exists http with schema private_net;
-- ... and, in case of defaults granted elsewhere, its functions are also closed to everyone but the database owner.
do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as sig
    from pg_proc p
    join pg_depend d on d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e'
    join pg_extension e on e.oid = d.refobjid and e.extname = 'http'
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;

-- ===== 2. Card reader and card attempts =====
create table public.card_readers (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  sumup_reader_id text not null,
  name text not null,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index card_readers_one_active on public.card_readers (store_id) where active;

-- One row per "ask the reader to take a card payment". Finished attempts never change again.
create table public.card_attempts (
  id uuid primary key default gen_random_uuid(),
  sale_id uuid not null references public.sales(id),
  store_id uuid not null references public.stores(id),
  staff_id uuid not null references public.staff(id),
  reader_id uuid not null references public.card_readers(id),
  amount_ore int not null check (amount_ore > 0),
  currency text not null,
  status text not null default 'pending' check (status in ('pending','successful','failed','cancelled')),
  client_transaction_id text unique,
  transaction_code text,
  failure_reason text,
  cancel_requested_at timestamptz,
  created_at timestamptz not null default now(),
  finished_at timestamptz
);
create unique index card_attempts_one_waiting on public.card_attempts (sale_id) where status = 'pending';
create index card_attempts_store_idx on public.card_attempts (store_id, status);

do $$
declare t text;
begin
  foreach t in array array['card_readers','card_attempts'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon, authenticated', t);
    execute format('grant select on table public.%I to authenticated', t);
    execute format('create policy %I on public.%I for select to authenticated using (private.is_store_member(store_id))',
                   t || '_select', t);
  end loop;
end $$;

create function private.card_attempt_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then raise exception 'card attempts can never be deleted'; end if;
  if old.status <> 'pending' then raise exception 'a finished card attempt can never be changed'; end if;
  if row(new.id, new.sale_id, new.store_id, new.staff_id, new.reader_id, new.amount_ore, new.currency, new.client_transaction_id, new.created_at)
     is distinct from
     row(old.id, old.sale_id, old.store_id, old.staff_id, old.reader_id, old.amount_ore, old.currency, old.client_transaction_id, old.created_at)
  then raise exception 'only the result of a card attempt may be filled in'; end if;
  return new;
end $$;
create trigger card_attempts_guard before update or delete on public.card_attempts
  for each row execute function private.card_attempt_guard();
create trigger card_attempts_no_truncate before truncate on public.card_attempts
  for each statement execute function private.frozen_guard();

-- ===== 3. Talking to SumUp =====
create function private.vault_secret(p_name text) returns text
language sql stable security definer set search_path = '' as $$
  select nullif(trim(s.decrypted_secret), '') from vault.decrypted_secrets s where s.name = p_name limit 1;
$$;

-- Calls SumUp. p_path may contain {mc}, replaced by the merchant code from the Vault.
create function private.sumup(p_method text, p_path text, p_body jsonb default null, out status int, out body jsonb)
language plpgsql security definer set search_path = '' as $$
declare v_key text := private.vault_secret('sumup_api_key');
        v_mc text := private.vault_secret('sumup_merchant_code');
        r private_net.http_response;
begin
  if v_key is null or v_mc is null then
    raise exception 'card payments are not set up yet: the SumUp key and merchant code must be added to the Supabase Vault';
  end if;
  if v_mc !~ '^[A-Za-z0-9]{3,32}$' then raise exception 'the SumUp merchant code in the Vault does not look right'; end if;
  perform private_net.http_set_curlopt('CURLOPT_TIMEOUT_MS', '6000');
  begin
    r := private_net.http(row(p_method, 'https://api.sumup.com' || replace(p_path, '{mc}', v_mc),
           array[private_net.http_header('Authorization', 'Bearer ' || v_key)],
           'application/json', p_body::text)::private_net.http_request);
  exception when others then
    raise exception 'cannot reach SumUp right now; check the internet connection and try again';
  end;
  status := r.status;
  begin
    body := nullif(r.content, '')::jsonb;
  exception when others then
    body := jsonb_build_object('message', left(r.content, 300));
  end;
  if status = 401 or status = 403 then
    raise exception 'SumUp refused the key in the Vault (check sumup_api_key and that it belongs to this merchant code)';
  end if;
end $$;

-- A short, plain reason from a SumUp error answer.
create function private.sumup_reason(p_status int, p_body jsonb) returns text
language sql immutable set search_path = '' as $$
  select left(coalesce(p_body #>> '{errors,detail}', p_body ->> 'detail', p_body ->> 'message', p_body ->> 'title',
                       p_body #>> '{errors,0,message}', 'error') || ' (SumUp ' || p_status || ')', 300);
$$;

-- ===== 4. Setup: is SumUp ready, pair and remove the reader =====
create function public.card_status(p_store uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_reader record;
begin
  if not private.is_store_member(p_store) then raise exception 'not allowed'; end if;
  select r.id, r.name into v_reader from public.card_readers r where r.store_id = p_store and r.active;
  return jsonb_build_object(
    'key_set', private.vault_secret('sumup_api_key') is not null,
    'merchant_set', private.vault_secret('sumup_merchant_code') is not null,
    'reader_id', v_reader.id, 'reader_name', v_reader.name);
end $$;

create function public.card_pair_reader(p_store uuid, p_code text, p_name text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_res record; v_sumup_id text; v_id uuid;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed'; end if;
  p_code := upper(trim(coalesce(p_code, '')));
  p_name := trim(coalesce(p_name, ''));
  if p_code !~ '^[A-Z0-9]{4,16}$' then raise exception 'the pairing code is the letters and numbers shown on the reader'; end if;
  if length(p_name) not between 1 and 40 then raise exception 'give the reader a name (up to 40 characters)'; end if;
  select * into v_res from private.sumup('POST', '/v0.1/merchants/{mc}/readers', jsonb_build_object('pairing_code', p_code, 'name', p_name));
  if v_res.status not between 200 and 299 then
    raise exception 'SumUp did not accept the pairing code: %', private.sumup_reason(v_res.status, v_res.body);
  end if;
  v_sumup_id := v_res.body ->> 'id';
  if v_sumup_id is null or v_sumup_id !~ '^[A-Za-z0-9_-]{1,64}$' then raise exception 'SumUp sent back an unexpected reader id'; end if;
  update public.card_readers set active = false where store_id = p_store and active;
  insert into public.card_readers (store_id, sumup_reader_id, name) values (p_store, v_sumup_id, p_name) returning id into v_id;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'card_reader_paired', 'card_reader', v_id::text, jsonb_build_object('name', p_name));
  return v_id;
end $$;

create function public.card_remove_reader(p_store uuid, p_reader uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed'; end if;
  update public.card_readers set active = false where id = p_reader and store_id = p_store and active;
  if not found then raise exception 'reader not found'; end if;
  insert into public.audit_log (store_id, action, entity, entity_id) values (p_store, 'card_reader_removed', 'card_reader', p_reader::text);
end $$;

-- ===== 5. Taking a card payment =====
-- Sends the order total (worked out by the server, never by the till) to the reader.
-- Returns {attempt_id, status, message}. If this order is already waiting on the reader, returns that attempt.
create function public.card_start(p_token text, p_sale uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_sale record; v_reader record; v_cur text; v_res record; v_ctid text; v_id uuid;
begin
  select * into v_staff from private.session_staff(p_token);
  select s.id, s.store_id, s.status, s.total_ore, s.order_no into v_sale from public.sales s
  where s.id = p_sale and s.store_id = v_staff.store_id for update;
  if not found then raise exception 'order not found'; end if;
  if v_sale.status <> 'pending' then raise exception 'this order is already paid or cancelled'; end if;
  if v_sale.total_ore <= 0 then raise exception 'there is nothing to pay by card'; end if;

  select a.id into v_id from public.card_attempts a where a.sale_id = p_sale and a.status = 'pending';
  if found then return jsonb_build_object('attempt_id', v_id, 'status', 'pending', 'message', 'already waiting on the reader'); end if;

  select r.id, r.sumup_reader_id into v_reader from public.card_readers r where r.store_id = v_staff.store_id and r.active;
  if not found then raise exception 'no card reader is paired yet; a manager can pair the SumUp Solo in the back office'; end if;
  select upper(coalesce(st.currency, 'DKK')) into v_cur from public.settings st where st.store_id = v_staff.store_id;
  v_cur := coalesce(v_cur, 'DKK');

  select * into v_res from private.sumup('POST', '/v0.1/merchants/{mc}/readers/' || v_reader.sumup_reader_id || '/checkout',
    jsonb_build_object('total_amount', jsonb_build_object('currency', v_cur, 'minor_unit', 2, 'value', v_sale.total_ore),
                       'description', 'Order #' || v_sale.order_no));
  v_ctid := v_res.body #>> '{data,client_transaction_id}';

  if v_res.status between 200 and 299 and v_ctid is not null then
    insert into public.card_attempts (sale_id, store_id, staff_id, reader_id, amount_ore, currency, client_transaction_id)
    values (p_sale, v_staff.store_id, v_staff.staff_id, v_reader.id, v_sale.total_ore, v_cur, v_ctid) returning id into v_id;
    insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
    values (v_staff.store_id, v_staff.staff_id, 'card_started', 'sale', p_sale::text,
      jsonb_build_object('order_no', v_sale.order_no, 'amount_ore', v_sale.total_ore, 'attempt', v_id));
    return jsonb_build_object('attempt_id', v_id, 'status', 'pending', 'message', 'waiting for the card');
  end if;

  -- The reader did not take it (offline, busy, ...). Keep a record and tell the till why.
  insert into public.card_attempts (sale_id, store_id, staff_id, reader_id, amount_ore, currency, status, failure_reason, finished_at)
  values (p_sale, v_staff.store_id, v_staff.staff_id, v_reader.id, v_sale.total_ore, v_cur, 'failed',
          private.sumup_reason(v_res.status, v_res.body), now()) returning id into v_id;
  return jsonb_build_object('attempt_id', v_id, 'status', 'failed',
    'message', 'The card reader did not start the payment. Check it is switched on and online, then try again.');
end $$;

-- Asks SumUp how the card payment went. Only SumUp's own answer, for the exact amount, makes the order paid.
create function public.card_check(p_token text, p_attempt uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_staff record; a record; v_res record; tx jsonb; v_st text; v_amount int; v_code text; v_no int;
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
    -- No transaction yet: the customer has not presented a card.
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

  if v_st = 'SUCCESSFUL' then
    v_amount := round((tx ->> 'amount')::numeric * 100);
    if v_amount is distinct from a.amount_ore or upper(coalesce(tx ->> 'currency', '')) <> a.currency then
      -- Money was taken, but not the amount of this order. Never mark it paid; flag it loudly.
      update public.card_attempts set status = 'failed', transaction_code = v_code, finished_at = now(),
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
    update public.card_attempts set status = 'successful', transaction_code = v_code, finished_at = now() where id = a.id;
    select s.order_no into v_no from public.sales s where s.id = a.sale_id;
    insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
    values (a.store_id, v_staff.staff_id, 'sale_paid', 'sale', a.sale_id::text,
      jsonb_build_object('order_no', v_no, 'method', 'card', 'total_ore', a.amount_ore, 'transaction_code', v_code));
    return jsonb_build_object('status', 'successful', 'sale_id', a.sale_id, 'transaction_code', v_code);
  elsif v_st in ('FAILED', 'CANCELLED') then
    update public.card_attempts set status = case v_st when 'FAILED' then 'failed' else 'cancelled' end,
      transaction_code = v_code, failure_reason = lower(v_st) || ' on the reader', finished_at = now() where id = a.id;
    return jsonb_build_object('status', case v_st when 'FAILED' then 'failed' else 'cancelled' end, 'sale_id', a.sale_id);
  end if;
  return jsonb_build_object('status', 'pending', 'sale_id', a.sale_id);
end $$;

-- Asks the reader to stop. The attempt stays "pending" until SumUp confirms how it ended
-- (the customer may already have paid), so the till keeps checking with card_check.
create function public.card_cancel(p_token text, p_attempt uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_staff record; a record; v_reader text; v_res record;
begin
  select * into v_staff from private.session_staff(p_token);
  select * into a from public.card_attempts c where c.id = p_attempt and c.store_id = v_staff.store_id for update;
  if not found then raise exception 'card payment not found'; end if;
  if a.status <> 'pending' then return; end if;
  select r.sumup_reader_id into v_reader from public.card_readers r where r.id = a.reader_id;
  select * into v_res from private.sumup('POST', '/v0.1/merchants/{mc}/readers/' || v_reader || '/terminate');
  update public.card_attempts set cancel_requested_at = coalesce(cancel_requested_at, now()) where id = a.id;
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (a.store_id, v_staff.staff_id, 'card_cancel_requested', 'sale', a.sale_id::text, jsonb_build_object('attempt', a.id));
end $$;

-- ===== 6. An order that is waiting for a card can't be cancelled until the card result is known =====
create or replace function public.cancel_sale(p_token text, p_sale uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_sale record;
begin
  select * into v_staff from private.session_staff(p_token);
  select s.id, s.store_id, s.status, s.order_no into v_sale from public.sales s
  where s.id = p_sale and s.store_id = v_staff.store_id for update;
  if not found then raise exception 'order not found'; end if;
  if v_sale.status <> 'pending' then raise exception 'only an unpaid order can be cancelled; paid orders need a refund'; end if;
  if exists (select 1 from public.card_attempts c where c.sale_id = p_sale and c.status = 'pending') then
    raise exception 'a card payment for this order is still waiting on the reader; cancel it on the till first';
  end if;
  perform private.finish_sale(p_sale, 'cancelled');
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_sale.store_id, v_staff.staff_id, 'sale_cancelled', 'sale', p_sale::text, jsonb_build_object('order_no', v_sale.order_no));
end $$;

-- Same for cash: no paying twice while the reader may still take the card.
create or replace function public.pay_cash(p_token text, p_sale uuid, p_tendered_ore int) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_sale record; v_change int;
begin
  select * into v_staff from private.session_staff(p_token);
  select s.id, s.store_id, s.status, s.total_ore, s.order_no into v_sale from public.sales s
  where s.id = p_sale and s.store_id = v_staff.store_id for update;
  if not found then raise exception 'order not found'; end if;
  if v_sale.status <> 'pending' then raise exception 'this order is already paid or cancelled'; end if;
  if exists (select 1 from public.card_attempts c where c.sale_id = p_sale and c.status = 'pending') then
    raise exception 'a card payment for this order is still waiting on the reader; cancel it on the till first';
  end if;
  if p_tendered_ore is null or p_tendered_ore < v_sale.total_ore then raise exception 'the cash given is less than the total'; end if;
  if p_tendered_ore > 10000000 then raise exception 'that cash amount is too large'; end if;
  v_change := p_tendered_ore - v_sale.total_ore;
  insert into public.payments (sale_id, store_id, method, amount_ore, tendered_ore, change_ore)
  values (p_sale, v_sale.store_id, 'cash', v_sale.total_ore, p_tendered_ore, v_change);
  perform private.finish_sale(p_sale, 'paid');
  insert into public.kitchen_tickets (sale_id, store_id) values (p_sale, v_sale.store_id);
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_sale.store_id, v_staff.staff_id, 'sale_paid', 'sale', p_sale::text,
    jsonb_build_object('order_no', v_sale.order_no, 'method', 'cash', 'total_ore', v_sale.total_ore));
  return jsonb_build_object('change_ore', v_change);
end $$;

-- ===== 7. Who may call what =====
revoke all on function private.vault_secret(text), private.sumup(text, text, jsonb), private.sumup_reason(int, jsonb),
  private.card_attempt_guard() from public, anon, authenticated;
revoke all on function public.card_status(uuid), public.card_pair_reader(uuid, text, text), public.card_remove_reader(uuid, uuid),
  public.card_start(text, uuid), public.card_check(text, uuid), public.card_cancel(text, uuid) from public, anon;
grant execute on function public.card_status(uuid), public.card_pair_reader(uuid, text, text), public.card_remove_reader(uuid, uuid),
  public.card_start(text, uuid), public.card_check(text, uuid), public.card_cancel(text, uuid) to authenticated;
