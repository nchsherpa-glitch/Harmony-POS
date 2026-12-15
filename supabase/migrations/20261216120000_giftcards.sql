-- Part 3: gift cards. Sold at the till (no moms: moms is due when the card is spent), used as a way to pay,
-- several per order. Each card's balance is the sum of a frozen ledger of moves, read under a row lock.

-- ===== 1. Lines and payments know about gift cards =====
alter table public.sale_lines drop constraint sale_lines_line_type_check,
  add constraint sale_lines_line_type_check check (line_type in ('item','meal','choice','extra','giftcard'));
alter table public.payments drop constraint payments_method_check,
  add constraint payments_method_check check (method in ('cash','card','giftcard'));

-- ===== 2. Cards, their codes and their ledger =====
create table public.gift_cards (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  value_ore int not null check (value_ore between 100 and 1000000),
  valid_until date not null,
  code_last4 text not null,
  sold_sale_id uuid not null references public.sales(id),
  sold_line_no int not null,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create index gift_cards_sold_idx on public.gift_cards (sold_sale_id);
create table private.gift_card_codes (
  card_id uuid primary key references public.gift_cards(id),
  store_id uuid not null references public.stores(id),
  code text not null,
  lookup text not null,
  unique (store_id, lookup)
);
revoke all on private.gift_card_codes from public, anon, authenticated;

-- issue (+value, when its sale is paid) · redeem (−, paying an order) · cancel (+, an order paid partly by card was cancelled)
-- refund (+, a refund put back on the card) · void (−balance, the bought card was refunded) · extend (0, valid-until changed)
create table public.gift_card_moves (
  seq bigint generated always as identity primary key,
  card_id uuid not null references public.gift_cards(id),
  store_id uuid not null references public.stores(id),
  sale_id uuid references public.sales(id),
  amount_ore int not null,
  kind text not null check (kind in ('issue','redeem','refund','cancel','void','extend')),
  created_at timestamptz not null default now(),
  check ((kind = 'extend') = (amount_ore = 0))
);
create index gift_card_moves_card_idx on public.gift_card_moves (card_id);
create index gift_card_moves_sale_idx on public.gift_card_moves (sale_id);
create trigger gift_card_moves_frozen before update or delete on public.gift_card_moves for each row execute function private.frozen_guard();
create trigger gift_card_moves_no_truncate before truncate on public.gift_card_moves for each statement execute function private.frozen_guard();

do $$
declare t text;
begin
  foreach t in array array['gift_cards','gift_card_moves'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon, authenticated', t);
    execute format('grant select on table public.%I to authenticated', t);
    execute format('create policy %I on public.%I for select to authenticated using (private.is_store_member(store_id))',
                   t || '_select', t);
  end loop;
end $$;

-- ===== 3. Helpers =====
-- 8 random characters without look-alikes, not yet used for this kind of code in this shop.
create function private.new_code8(p_store uuid, p_kind text) returns text
language plpgsql volatile security definer set search_path = '' as $$
declare v_abc constant text := '23456789ABCDEFGHJKMNPQRSTUVWXYZ'; b bytea; v_raw text; i int;
begin
  loop
    b := extensions.gen_random_bytes(8); v_raw := '';
    for i in 0..7 loop v_raw := v_raw || substr(v_abc, 1 + get_byte(b, i) % 31, 1); end loop;
    exit when not exists (select 1 from private.gift_card_codes c where c.store_id = p_store
                          and c.lookup = private.code_fingerprint(p_store, p_kind || v_raw));
  end loop;
  return v_raw;
end $$;

-- Codes are typed in any case, with or without spaces, dashes and the HGC at the front.
create function private.gift_code_norm(p_code text) returns text
language sql immutable set search_path = '' as $$
  select case when length(n) = 11 and left(n, 3) = 'HGC' then substr(n, 4) else n end
  from (select upper(regexp_replace(coalesce(p_code, ''), '[\s-]', '', 'g')) n) x $$;

create function private.find_gift_card(p_store uuid, p_code text) returns public.gift_cards
language sql stable security definer set search_path = '' as $$
  select g.* from private.gift_card_codes c join public.gift_cards g on g.id = c.card_id
  where c.store_id = p_store and c.lookup = private.code_fingerprint(p_store, 'giftcard:' || private.gift_code_norm(p_code)) $$;

create function private.gift_card_balance(p_card uuid) returns int
language sql stable security definer set search_path = '' as $$
  select coalesce(sum(m.amount_ore), 0)::int from public.gift_card_moves m where m.card_id = p_card $$;

-- Why a card can't pay today: null when it can.
create function private.gift_card_problem(c public.gift_cards) returns text
language sql stable security definer set search_path = '' as $$
  select case
    when c.id is null then 'unknown'
    when not exists (select 1 from public.gift_card_moves m where m.card_id = c.id and m.kind = 'issue') then 'not_paid'
    when not c.active then 'off'
    when private.business_day_at(c.store_id, now()) > c.valid_until then 'expired'
    when private.gift_card_balance(c.id) <= 0 then 'empty'
  end $$;

-- ===== 4. Whatever finishes an order, the ledger follows =====
-- Paid: the cards sold in it get their money. Cancelled: what was taken from cards for it goes back.
create function private.sales_finished() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'paid' and new.kind = 'sale' then
    insert into public.gift_card_moves (card_id, store_id, sale_id, amount_ore, kind)
    select g.id, g.store_id, new.id, g.value_ore, 'issue' from public.gift_cards g where g.sold_sale_id = new.id order by g.sold_line_no;
  elsif new.status = 'cancelled' then
    insert into public.gift_card_moves (card_id, store_id, sale_id, amount_ore, kind)
    select m.card_id, m.store_id, new.id, -m.amount_ore, 'cancel' from public.gift_card_moves m
    where m.sale_id = new.id and m.kind = 'redeem' order by m.seq;
  end if;
  return null;
end $$;
create trigger sales_finished after update of status on public.sales
  for each row when (old.status = 'pending' and new.status <> 'pending') execute function private.sales_finished();

-- An order with nothing but gift cards has nothing for the kitchen.
create function private.kitchen_food_only() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.sale_lines l where l.sale_id = new.sale_id and l.line_type <> 'giftcard') then return null; end if;
  return new;
end $$;
create trigger kitchen_food_only before insert on public.kitchen_tickets for each row execute function private.kitchen_food_only();

-- ===== 5. Selling: create_sale takes {"giftcard": {"value_ore", "valid_until"}} lines =====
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
  v_raw text; v_card uuid; v_c jsonb;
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
    v_qty := coalesce((v_line->>'qty')::int, 1);
    if v_qty < 1 or v_qty > 99 then raise exception 'quantity must be between 1 and 99'; end if;
    select mi.id, mi.name, mi.kind, mi.price_ore, mi.active into v_item
    from public.menu_items mi where mi.id = (v_line->>'item_id')::uuid and mi.store_id = v_store;
    if not found then raise exception 'an item in this order is no longer on the menu'; end if;
    if not v_item.active then raise exception '% is sold out', v_item.name; end if;

    n := n + 1; v_parent := n; v_top := v_top || n; v_all_top := v_all_top || n; v_pos := v_pos || n;
    v_lines := v_lines || jsonb_build_object('line_no', n, 'parent_line_no', null, 'line_type', v_item.kind, 'item_id', v_item.id,
      'name', v_item.name, 'qty', v_qty, 'unit_price_ore', v_item.price_ore, 'line_total_ore', v_item.price_ore * v_qty);

    if v_item.kind = 'item' then
      if jsonb_array_length(coalesce(v_line->'choices', '[]'::jsonb)) > 0 then raise exception 'only meal deals have choices'; end if;
      v_extra := private.extras_lines(v_store, v_item.id, v_line->'extras', v_parent, n, v_qty);
      v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);
    else
      if jsonb_array_length(coalesce(v_line->'extras', '[]'::jsonb)) > 0 then raise exception 'extras go on the items inside a meal'; end if;
      select count(*) into v_cnt from public.meal_slots s where s.meal_item_id = v_item.id;
      if jsonb_array_length(coalesce(v_line->'choices', '[]'::jsonb)) <> v_cnt then
        raise exception 'please make one choice for every step of %', v_item.name;
      end if;
      for v_slot in select s.id, s.name from public.meal_slots s where s.meal_item_id = v_item.id order by s.sort loop
        v_choice := null;
        select c into v_choice from jsonb_array_elements(v_line->'choices') c where (c->>'slot_id')::uuid = v_slot.id;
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
        v_extra := private.extras_lines(v_store, v_opt.id, v_choice->'extras', n, n, v_qty);
        v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);
      end loop;
    end if;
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

  insert into public.sale_lines (sale_id, store_id, line_no, parent_line_no, line_type, item_id, modifier_id, slot_name, name, qty,
    unit_price_ore, line_total_ore, discount_ore)
  select v_sale, v_store, r.line_no, r.parent_line_no, r.line_type, r.item_id, r.modifier_id, r.slot_name, r.name, r.qty,
    r.unit_price_ore, r.line_total_ore, coalesce(r.discount_ore, 0)
  from jsonb_to_recordset(v_lines) as r(line_no int, parent_line_no int, line_type text, item_id uuid, modifier_id uuid,
    slot_name text, name text, qty int, unit_price_ore int, line_total_ore int, discount_ore int);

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

-- ===== 6. Till: check a card; the full codes of cards just sold, for the receipt =====
create function public.check_gift_card(p_token text, p_code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_staff record; c public.gift_cards; v_problem text;
begin
  select * into v_staff from private.session_staff(p_token);
  c := private.find_gift_card(v_staff.store_id, p_code);
  v_problem := private.gift_card_problem(c);
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'gift_card_checked', 'gift_card', c.id::text,
          jsonb_build_object('ok', v_problem is null, 'reason', coalesce(v_problem, 'ok')));
  if v_problem is not null then return jsonb_build_object('ok', false, 'reason', v_problem); end if;
  return jsonb_build_object('ok', true, 'card_id', c.id, 'last4', c.code_last4, 'balance_ore', private.gift_card_balance(c.id),
    'valid_until', c.valid_until);
end $$;

-- Only for 15 minutes after the order is paid (printing its receipt); later reprints show the last 4 characters only.
create function public.gift_card_codes_for_sale(p_token text, p_sale uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_sale record; v jsonb;
begin
  select * into v_staff from private.session_staff(p_token);
  select s.status, s.finished_at, s.order_no into v_sale from public.sales s where s.id = p_sale and s.store_id = v_staff.store_id;
  if not found or v_sale.status <> 'paid' or v_sale.finished_at < now() - interval '15 minutes' then return '[]'::jsonb; end if;
  select jsonb_agg(jsonb_build_object('card_id', g.id, 'code', c.code, 'value_ore', g.value_ore, 'valid_until', g.valid_until)
                   order by g.sold_line_no) into v
  from public.gift_cards g join private.gift_card_codes c on c.card_id = g.id where g.sold_sale_id = p_sale;
  if v is null then return '[]'::jsonb; end if;
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_staff.store_id, v_staff.staff_id, 'gift_card_code_shown', 'sale', p_sale::text, jsonb_build_object('order_no', v_sale.order_no));
  return v;
end $$;

-- ===== 7. Back office (managers and owner) =====
create function public.find_gift_card_admin(p_store uuid, p_code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare c public.gift_cards;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  c := private.find_gift_card(p_store, p_code);
  if c.id is null then return null; end if;
  return jsonb_build_object('card_id', c.id, 'last4', c.code_last4, 'value_ore', c.value_ore, 'balance_ore', private.gift_card_balance(c.id),
    'valid_until', c.valid_until, 'active', c.active, 'problem', private.gift_card_problem(c),
    'moves', (select coalesce(jsonb_agg(jsonb_build_object('kind', m.kind, 'amount_ore', m.amount_ore, 'sale_id', m.sale_id,
                'order_no', s.order_no, 'business_day', s.business_day, 'created_at', m.created_at) order by m.seq), '[]'::jsonb)
              from public.gift_card_moves m left join public.sales s on s.id = m.sale_id where m.card_id = c.id));
end $$;

-- Switch a card off (lost) or on again, and/or change its valid-until date.
create function public.set_gift_card(p_store uuid, p_card uuid, p_active boolean, p_valid_until date) returns void
language plpgsql security definer set search_path = '' as $$
declare c public.gift_cards; v_day date;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  select * into c from public.gift_cards g where g.id = p_card and g.store_id = p_store for update;
  if not found then raise exception 'gift card not found'; end if;
  if p_valid_until is not null and p_valid_until <> c.valid_until then
    v_day := private.business_day_at(p_store, now());
    if p_valid_until < v_day or p_valid_until > v_day + interval '10 years' then
      raise exception 'choose a valid-until date from today up to 10 years ahead';
    end if;
    insert into public.gift_card_moves (card_id, store_id, amount_ore, kind) values (c.id, p_store, 0, 'extend');
  end if;
  update public.gift_cards g set active = coalesce(p_active, c.active), valid_until = coalesce(p_valid_until, c.valid_until) where g.id = c.id;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'gift_card_changed', 'gift_card', c.id::text, jsonb_build_object('active', coalesce(p_active, c.active),
    'valid_until', coalesce(p_valid_until, c.valid_until), 'was_active', c.active, 'was_valid_until', c.valid_until));
end $$;

-- ===== 8. Who may call what =====
revoke all on function private.new_code8(uuid, text), private.gift_code_norm(text), private.find_gift_card(uuid, text),
  private.gift_card_balance(uuid), private.gift_card_problem(public.gift_cards), private.sales_finished(), private.kitchen_food_only()
  from public, anon, authenticated;
revoke all on function public.check_gift_card(text, text), public.gift_card_codes_for_sale(text, uuid),
  public.find_gift_card_admin(uuid, text), public.set_gift_card(uuid, uuid, boolean, date) from public, anon;
grant execute on function public.check_gift_card(text, text), public.gift_card_codes_for_sale(text, uuid),
  public.find_gift_card_admin(uuid, text), public.set_gift_card(uuid, uuid, boolean, date) to authenticated;
revoke all on function public.create_sale(text, text, jsonb, jsonb) from public, anon;
grant execute on function public.create_sale(text, text, jsonb, jsonb) to authenticated;

-- ===== 9. Paying with gift cards; cash and card charge only what is still to pay =====
create function private.still_to_pay(p_sale uuid) returns int
language sql stable security definer set search_path = '' as $$
  select s.total_ore - coalesce((select sum(p.amount_ore) from public.payments p where p.sale_id = s.id), 0)::int
  from public.sales s where s.id = p_sale $$;

-- Takes what is on the card, up to what is still to pay. When nothing is left to pay, the order is paid.
-- Answers {ok:false, reason} for a card that can't be used (unknown | not_paid | off | expired | empty | already_used).
create function public.pay_giftcard(p_token text, p_sale uuid, p_code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_sale record; c public.gift_cards; v_problem text; v_due int; v_bal int; v_use int;
begin
  select * into v_staff from private.session_staff(p_token);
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
  c := private.find_gift_card(v_staff.store_id, p_code);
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
end $$;

-- Cash: same as before, for what is still to pay.
create or replace function public.pay_cash(p_token text, p_sale uuid, p_tendered_ore int) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_sale record; v_change int; v_due int;
begin
  select * into v_staff from private.session_staff(p_token);
  select s.id, s.store_id, s.status, s.total_ore, s.order_no into v_sale from public.sales s
  where s.id = p_sale and s.store_id = v_staff.store_id for update;
  if not found then raise exception 'order not found'; end if;
  if v_sale.status <> 'pending' then raise exception 'this order is already paid or cancelled'; end if;
  if exists (select 1 from public.card_attempts c where c.sale_id = p_sale and c.status = 'pending') then
    raise exception 'a card payment for this order is still waiting on the reader; cancel it on the till first';
  end if;
  v_due := private.still_to_pay(p_sale);
  if p_tendered_ore is null or p_tendered_ore < v_due then raise exception 'the cash given is less than the total'; end if;
  if p_tendered_ore > 10000000 then raise exception 'that cash amount is too large'; end if;
  v_change := p_tendered_ore - v_due;
  insert into public.payments (sale_id, store_id, method, amount_ore, tendered_ore, change_ore)
  values (p_sale, v_sale.store_id, 'cash', v_due, p_tendered_ore, v_change);
  perform private.finish_sale(p_sale, 'paid');
  insert into public.kitchen_tickets (sale_id, store_id) values (p_sale, v_sale.store_id);
  insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
  values (v_sale.store_id, v_staff.staff_id, 'sale_paid', 'sale', p_sale::text,
    jsonb_build_object('order_no', v_sale.order_no, 'method', 'cash', 'total_ore', v_sale.total_ore, 'cash_ore', v_due));
  return jsonb_build_object('change_ore', v_change);
end $$;

-- Card: same as before, for what is still to pay.
create or replace function public.card_start(p_token text, p_sale uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_staff record; v_sale record; v_reader record; v_cur text; v_res record; v_ctid text; v_id uuid; v_due int;
begin
  select * into v_staff from private.session_staff(p_token);
  select s.id, s.store_id, s.status, s.total_ore, s.order_no into v_sale from public.sales s
  where s.id = p_sale and s.store_id = v_staff.store_id for update;
  if not found then raise exception 'order not found'; end if;
  if v_sale.status <> 'pending' then raise exception 'this order is already paid or cancelled'; end if;
  v_due := private.still_to_pay(p_sale);  -- gift cards may already have paid part of it
  if v_due <= 0 then raise exception 'there is nothing to pay by card'; end if;

  select a.id into v_id from public.card_attempts a where a.sale_id = p_sale and a.status = 'pending';
  if found then return jsonb_build_object('attempt_id', v_id, 'status', 'pending', 'message', 'already waiting on the reader'); end if;

  select r.id, r.sumup_reader_id into v_reader from public.card_readers r where r.store_id = v_staff.store_id and r.active;
  if not found then raise exception 'no card reader is paired yet; a manager can pair the SumUp Solo in the back office'; end if;
  select upper(coalesce(st.currency, 'DKK')) into v_cur from public.settings st where st.store_id = v_staff.store_id;
  v_cur := coalesce(v_cur, 'DKK');

  select * into v_res from private.sumup('POST', '/v0.1/merchants/{mc}/readers/' || v_reader.sumup_reader_id || '/checkout',
    jsonb_build_object('total_amount', jsonb_build_object('currency', v_cur, 'minor_unit', 2, 'value', v_due),
                       'description', 'Order #' || v_sale.order_no));
  v_ctid := v_res.body #>> '{data,client_transaction_id}';

  if v_res.status between 200 and 299 and v_ctid is not null then
    insert into public.card_attempts (sale_id, store_id, staff_id, reader_id, amount_ore, currency, client_transaction_id)
    values (p_sale, v_staff.store_id, v_staff.staff_id, v_reader.id, v_due, v_cur, v_ctid) returning id into v_id;
    insert into public.audit_log (store_id, staff_id, action, entity, entity_id, details)
    values (v_staff.store_id, v_staff.staff_id, 'card_started', 'sale', p_sale::text,
      jsonb_build_object('order_no', v_sale.order_no, 'amount_ore', v_due, 'attempt', v_id));
    return jsonb_build_object('attempt_id', v_id, 'status', 'pending', 'message', 'waiting for the card');
  end if;

  -- The reader did not take it (offline, busy, ...). Keep a record and tell the till why.
  insert into public.card_attempts (sale_id, store_id, staff_id, reader_id, amount_ore, currency, status, failure_reason, finished_at)
  values (p_sale, v_staff.store_id, v_staff.staff_id, v_reader.id, v_due, v_cur, 'failed',
          private.sumup_reason(v_res.status, v_res.body), now()) returning id into v_id;
  return jsonb_build_object('attempt_id', v_id, 'status', 'failed',
    'message', 'The card reader did not start the payment. Check it is switched on and online, then try again.');
end $$;

revoke all on function private.still_to_pay(uuid) from public, anon, authenticated;
revoke all on function public.pay_giftcard(text, uuid, text) from public, anon;
grant execute on function public.pay_giftcard(text, uuid, text) to authenticated;
