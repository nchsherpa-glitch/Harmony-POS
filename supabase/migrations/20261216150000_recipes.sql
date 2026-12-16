-- Recipes and leave-outs: the recipe (menu_items.ingredients) is shown to guests and the kitchen, one ingredient per line.
-- A guest may ask to leave ingredients out: each becomes a free 'remove' line under the item ("NO Onion" in the kitchen).

-- ===== 1. Lines know about leave-outs =====
alter table public.sale_lines drop constraint sale_lines_line_type_check,
  add constraint sale_lines_line_type_check check (line_type in ('item','meal','choice','extra','giftcard','remove'));

-- ===== 2. Helpers =====
-- The recipe as a list: split on new lines and commas, trimmed, no empties, the first spelling of each (any case), in written order.
create function private.recipe_list(p_text text) returns text[]
language sql immutable set search_path = '' as $$
  select coalesce(array_agg(w order by pos), '{}'::text[]) from (
    select distinct on (lower(w)) w, pos
    from (select btrim(p) as w, pos from regexp_split_to_table(coalesce(p_text, ''), '[\n\r,]+') with ordinality s(p, pos)) x
    where w <> '' order by lower(w), pos) q
$$;

-- Leave-out lines for one item (or meal choice): free, under p_parent, numbered after p_start, spelled as in the recipe.
create function private.remove_lines(p_store uuid, p_item uuid, p_remove jsonb, p_parent int, p_start int, p_qty int) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_out jsonb := '[]'::jsonb; v_recipe text[]; v_e jsonb; v_name text; v_seen text[] := '{}'; n int := p_start;
begin
  if p_remove is null or p_remove = 'null'::jsonb then return v_out; end if;
  if jsonb_typeof(p_remove) <> 'array' then raise exception 'leave-outs must be a list'; end if;
  if jsonb_array_length(p_remove) = 0 then return v_out; end if;
  if jsonb_array_length(p_remove) > 20 then raise exception 'at most 20 ingredients can be left out'; end if;
  select private.recipe_list(mi.ingredients) into v_recipe from public.menu_items mi where mi.id = p_item and mi.store_id = p_store;
  for v_e in select * from jsonb_array_elements(p_remove) loop
    v_name := null;
    if jsonb_typeof(v_e) = 'string' then
      select r into v_name from unnest(coalesce(v_recipe, '{}')) r where lower(r) = lower(btrim(v_e #>> '{}')) limit 1;
    end if;
    if v_name is null then raise exception 'that ingredient is not in the recipe any more'; end if;
    if lower(v_name) = any(v_seen) then raise exception 'the same ingredient was left out twice'; end if;
    v_seen := v_seen || lower(v_name);
    n := n + 1;
    v_out := v_out || jsonb_build_object('line_no', n, 'parent_line_no', p_parent, 'line_type', 'remove', 'name', v_name,
      'qty', p_qty, 'unit_price_ore', 0, 'line_total_ore', 0);
  end loop;
  return v_out;
end $$;

-- ===== 3. Selling: items and meal choices take "remove": ["Onion", ...] =====
-- p_lines: [{"item_id", "qty", "extras": [modifier_id], "remove": [text],
--            "choices": [{"slot_id", "item_id", "extras": [modifier_id], "remove": [text]}]}]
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
      v_extra := private.remove_lines(v_store, v_item.id, v_line->'remove', v_parent, n, v_qty);
      v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);
    else
      if jsonb_array_length(coalesce(v_line->'extras', '[]'::jsonb)) > 0 then raise exception 'extras go on the items inside a meal'; end if;
      if v_line->'remove' is not null and v_line->'remove' <> '[]'::jsonb then raise exception 'leave-outs go on the items inside a meal'; end if;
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
        v_choice_no := n;
        v_extra := private.extras_lines(v_store, v_opt.id, v_choice->'extras', v_choice_no, n, v_qty);
        v_lines := v_lines || v_extra; n := n + jsonb_array_length(v_extra);
        v_extra := private.remove_lines(v_store, v_opt.id, v_choice->'remove', v_choice_no, n, v_qty);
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

-- ===== 4. Reports: a leave-out is not an item sold =====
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
                  'giftcard_out_ore', coalesce(sum(p.amount_ore) filter (where p.method = 'giftcard' and x.kind = 'refund'), 0))
                from paid x join public.payments p on p.sale_id = x.id),
    'dine', (select jsonb_build_object('eat_in_ore', coalesce(sum(sign * food_ore) filter (where dine = 'eat_in'), 0),
                                       'takeaway_ore', coalesce(sum(sign * food_ore) filter (where dine = 'takeaway'), 0)) from paid),
    'staff', (select coalesce(jsonb_agg(v order by v ->> 'name'), '[]'::jsonb) from (
                select jsonb_build_object('staff_id', st.id, 'name', st.display_name,
                  'sales_count', count(*) filter (where x.kind = 'sale'),
                  'sales_ore', coalesce(sum(x.food_ore) filter (where x.kind = 'sale'), 0),
                  'refunds_count', count(*) filter (where x.kind = 'refund'),
                  'refunds_ore', coalesce(sum(x.food_ore) filter (where x.kind = 'refund'), 0)) v
                from paid x join public.staff st on st.id = x.staff_id group by st.id, st.display_name) q),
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

-- ===== 5. Who may call what =====
revoke all on function private.recipe_list(text), private.remove_lines(uuid, uuid, jsonb, int, int, int) from public, anon, authenticated;
revoke all on function private.period_report(uuid, bigint, bigint) from public, anon, authenticated;
revoke all on function public.create_sale(text, text, jsonb, jsonb) from public, anon;
grant execute on function public.create_sale(text, text, jsonb, jsonb) to authenticated;
