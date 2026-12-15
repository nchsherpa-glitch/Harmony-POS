-- Part 3 tests: gift cards (sold at the till, used as a way to pay, balance kept in a frozen ledger).
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-00000000095a','owner95@x'), ('00000000-0000-0000-0000-00000000095b','till95@x'),
  ('00000000-0000-0000-0000-00000000095c','owner96@x');
insert into public.stores (id, name) values ('95000000-0000-0000-0000-000000000095','Gift Shop'), ('95000000-0000-0000-0000-000000000096','Other Gift Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('95000000-0000-0000-0000-000000000095', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('95000000-0000-0000-0000-000000000095','00000000-0000-0000-0000-00000000095a','owner', now()),
  ('95000000-0000-0000-0000-000000000095','00000000-0000-0000-0000-00000000095b','till', now()),
  ('95000000-0000-0000-0000-000000000096','00000000-0000-0000-0000-00000000095c','owner', now());

-- Owner: staff, menu, a 10 % order discount.
set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000095a';
do $$
declare s uuid := '95000000-0000-0000-0000-000000000095'; c uuid;
begin
  insert into t.vars values ('g_cash', public.upsert_staff(s, null, 'Cash95', 'cashier', '151515', true));
  insert into t.vars values ('g_mgr', public.upsert_staff(s, null, 'Mgr95', 'manager', '252525', true));
  perform t.unlock(s, 'manager');
  c := public.save_category(s, null, 'Burgers', 1, true);
  insert into t.vars values ('g_burger', public.save_item(s, null, c, 'Burger', 'item', 6500, true, 1, null, null));
  insert into t.vars values ('g_coke', public.save_item(s, null, c, 'Coke', 'item', 2500, true, 2, null, null));
  insert into t.vars values ('g_student', public.save_discount(s, null, 'Student', 'percent', 10, 'order', true));
  insert into t.vars values ('g_half', public.save_discount(s, null, 'Half', 'percent', 50, 'item', true));
end $$;
reset role;

-- Helpers for this file.
create function t.gtok() returns text language sql stable as $$ select t.v('g_tok') $$;
create function t.card(p_value int, p_until text default null) returns jsonb language sql immutable as $$
  select jsonb_build_object('giftcard', jsonb_build_object('value_ore', p_value, 'valid_until', p_until)) $$;
create function t.food(p_item text, p_qty int default 1) returns jsonb language sql stable as $$
  select jsonb_build_object('item_id', t.v(p_item), 'qty', p_qty) $$;
grant execute on function t.gtok(), t.card(int, text), t.food(text, int) to authenticated;

-- ===== Task 1: selling a gift card =====
set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000095b';
do $$
declare s uuid := '95000000-0000-0000-0000-000000000095'; tok text; r jsonb; sid uuid; card public.gift_cards; code text; j jsonb;
begin
  tok := (select token from public.start_staff_session_by_code(s, '151515'));
  insert into t.vars values ('g_tok', tok);
  insert into t.vars values ('g_mtok', (select token from public.start_staff_session_by_code(s, '252525')));

  -- Burger 65 kr + gift card 200 kr, Student 10 %: the discount and moms are on the food only.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(t.food('g_burger'), t.card(20000)),
    jsonb_build_array(jsonb_build_object('source','preset','discount_id',t.v('g_student'))));
  sid := (r->>'sale_id')::uuid;
  if (r->>'total_ore')::int <> 25850 or (r->>'vat_ore')::int <> 1170 or (r->>'discount_ore')::int <> 650 then raise exception 'totals wrong: %', r; end if;
  if (select array_agg(line_type || ':' || line_total_ore || ':' || discount_ore order by line_no) from public.sale_lines where sale_id = sid)
     <> array['item:6500:650', 'giftcard:20000:0'] then raise exception 'lines wrong'; end if;
  if (select name || '/' || qty || '/' || coalesce(item_id::text, '-') from public.sale_lines where sale_id = sid and line_no = 2) <> 'Gift card/1/-' then raise exception 'card line wrong'; end if;
  select * into card from public.gift_cards where sold_sale_id = sid;
  if card.value_ore <> 20000 or card.sold_line_no <> 2 or not card.active then raise exception 'card row wrong'; end if;
  -- Valid-until left out: 3 years from the business day.
  if card.valid_until <> (select business_day from public.sales where id = sid) + interval '3 years' then raise exception 'default valid-until wrong: %', card.valid_until; end if;
  perform t.expect_error('select code from private.gift_card_codes', 'permission denied');
  perform t.expect_error('select code from public.gift_cards', 'column "code" does not exist');
  perform t.expect_error(format('update public.gift_cards set value_ore = 1 where id = %L', card.id), 'permission denied');
  insert into t.vars values ('g_sale1', sid), ('g_card1', card.id);

  -- Not usable before its order is paid; no codes for an unpaid order.
  if public.gift_card_codes_for_sale(tok, sid) <> '[]'::jsonb then raise exception 'codes before payment'; end if;
  perform public.pay_cash(tok, sid, 25850);
  j := public.gift_card_codes_for_sale(tok, sid);
  code := j->0->>'code';
  if code !~ '^HGC-[2-9A-HJKMNP-Z]{4}-[2-9A-HJKMNP-Z]{4}$' or (j->0->>'value_ore')::int <> 20000 or j->0->>'card_id' <> card.id::text
    then raise exception 'codes wrong: %', j; end if;
  if card.code_last4 <> right(code, 4) then raise exception 'last 4 wrong'; end if;
  insert into t.vars values ('g_code1', code);

  -- Checking: any way of typing it works.
  j := public.check_gift_card(tok, lower(replace(code, '-', ' ')));
  if not (j->>'ok')::boolean or (j->>'balance_ore')::int <> 20000 or j->>'last4' <> card.code_last4 or j->>'valid_until' <> card.valid_until::text
    then raise exception 'check failed: %', j; end if;
  if not (public.check_gift_card(tok, substr(replace(code, '-', ''), 4))->>'ok')::boolean then raise exception 'code without HGC not found'; end if;
  if public.check_gift_card(tok, 'HGC-2222-2222')->>'reason' <> 'unknown' then raise exception 'unknown card'; end if;

  -- Rules for selling cards.
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway', jsonb_build_array(t.card(50))), 'a gift card value must be between 1 and 10.000 kr.');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway', jsonb_build_array(t.card(1000001))), 'a gift card value must be between 1 and 10.000 kr.');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway', jsonb_build_array(t.card(10000, (current_date - 1)::text))), 'choose a valid-until date from today up to 10 years ahead');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway', jsonb_build_array(t.card(10000, (current_date + interval '11 years')::date::text))), 'choose a valid-until date from today up to 10 years ahead');
  perform t.expect_error(format('select public.create_sale(%L, %L, %L)', tok, 'takeaway',
    (select jsonb_agg(t.card(10000)) from generate_series(1, 6))), 'at most 5 gift cards on one order');
  -- An item discount points at a food line; a gift card line can't take one.
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'takeaway', jsonb_build_array(t.card(10000), t.food('g_coke')),
    jsonb_build_array(jsonb_build_object('source','preset','discount_id',t.v('g_half'),'line',1))), 'choose the item for this discount');
  -- A gift card in the middle: the item discount on the coke (position 3) works on the coke alone.
  r := public.create_sale(tok, 'eat_in', jsonb_build_array(t.food('g_burger'), t.card(10000, (current_date + 400)::text), t.food('g_coke')),
    jsonb_build_array(jsonb_build_object('source','preset','discount_id',t.v('g_half'),'line',3)));
  if (r->>'total_ore')::int <> 6500 + 10000 + 1250 or (select array_agg(discount_ore order by line_no) from public.sale_lines where sale_id = (r->>'sale_id')::uuid) <> array[0, 0, 1250]
    then raise exception 'discount next to a card wrong: %', r; end if;
  if (select valid_until from public.gift_cards where sold_sale_id = (r->>'sale_id')::uuid) <> current_date + 400 then raise exception 'chosen valid-until not kept'; end if;
  -- An order discount with only gift cards has nothing to discount.
  perform t.expect_error(format('select public.create_sale(%L, %L, %L, %L)', tok, 'takeaway', jsonb_build_array(t.card(10000)),
    jsonb_build_array(jsonb_build_object('source','preset','discount_id',t.v('g_student')))), 'nothing left to discount');
  -- A cancelled card sale never gets money.
  perform public.cancel_sale(tok, (r->>'sale_id')::uuid);
  if exists (select 1 from public.gift_card_moves m join public.gift_cards g on g.id = m.card_id where g.sold_sale_id = (r->>'sale_id')::uuid)
    then raise exception 'cancelled card got money'; end if;

  -- A card-only order goes nowhere near the kitchen; a food order does.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(t.card(5000)));
  if (r->>'vat_ore')::int <> 0 or (r->>'total_ore')::int <> 5000 then raise exception 'card-only totals wrong: %', r; end if;
  perform public.pay_cash(tok, (r->>'sale_id')::uuid, 5000);
  if exists (select 1 from public.kitchen_tickets where sale_id = (r->>'sale_id')::uuid) then raise exception 'card-only order in the kitchen'; end if;
  if not exists (select 1 from public.kitchen_tickets where sale_id = sid) then raise exception 'food order missing from the kitchen'; end if;
  insert into t.vars values ('g_card50_sale', r->>'sale_id');
end $$;
reset role;
do $$ begin
  -- The ledger: one issue move for the paid card, frozen.
  if (select array_agg(kind || ':' || amount_ore) from public.gift_card_moves where card_id = t.v('g_card1')::uuid) <> array['issue:20000'] then raise exception 'issue move wrong'; end if;
  if not exists (select 1 from public.audit_log where action = 'gift_card_checked') then raise exception 'check not logged'; end if;
  if not exists (select 1 from public.audit_log where action = 'gift_card_code_shown') then raise exception 'code shown not logged'; end if;
  begin
    update public.gift_card_moves set amount_ore = 1;
    raise exception 'moves must be frozen';
  exception when others then if sqlerrm = 'moves must be frozen' then raise; end if;
  end;
  -- Every finished sale still matches its hash.
  if exists (select 1 from public.sales s where s.hash is not null and s.hash <> private.sale_hash(s.id, s.status, s.finished_at, s.chain_seq, s.prev_hash))
    then raise exception 'hash mismatch'; end if;
end $$;
-- After 15 minutes the till can no longer read the full code (reprints show the last 4 only).
set test.uid = '00000000-0000-0000-0000-00000000095b';
do $$ begin
  alter table public.sales disable trigger sales_guard;
  update public.sales set finished_at = finished_at - interval '16 minutes' where id = t.v('g_sale1')::uuid;
  if public.gift_card_codes_for_sale(t.gtok(), t.v('g_sale1')::uuid) <> '[]'::jsonb then raise exception 'code still shown after 15 minutes'; end if;
  raise exception 'undo';
exception when others then if sqlerrm <> 'undo' then raise; end if;
end $$;

-- Back office: a manager finds a card, sees its history, switches it off and extends it.
set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000095a';
do $$
declare s uuid := '95000000-0000-0000-0000-000000000095'; j jsonb; card uuid := t.v('g_card1')::uuid;
begin
  perform t.unlock(s, 'manager');
  j := public.find_gift_card_admin(s, t.v('g_code1'));
  if j->>'card_id' <> card::text or (j->>'balance_ore')::int <> 20000 or (j->>'value_ore')::int <> 20000 or not (j->>'active')::boolean
     or jsonb_array_length(j->'moves') <> 1 or j->'moves'->0->>'kind' <> 'issue' or j->'moves'->0->>'order_no' is null then raise exception 'find wrong: %', j; end if;
  if public.find_gift_card_admin(s, 'HGC-2222-2222') is not null then raise exception 'unknown card found'; end if;
  perform public.set_gift_card(s, card, false, (j->>'valid_until')::date);
end $$;
set test.uid = '00000000-0000-0000-0000-00000000095b';
do $$ begin
  if public.check_gift_card(t.gtok(), t.v('g_code1'))->>'reason' <> 'off' then raise exception 'switched-off card still usable'; end if;
end $$;
set test.uid = '00000000-0000-0000-0000-00000000095a';
do $$
declare s uuid := '95000000-0000-0000-0000-000000000095'; card uuid := t.v('g_card1')::uuid;
begin
  perform public.set_gift_card(s, card, true, current_date + 1000);
  if (select valid_until from public.gift_cards where id = card) <> current_date + 1000 then raise exception 'not extended'; end if;
  if (select count(*) from public.gift_card_moves where card_id = card and kind = 'extend' and amount_ore = 0) <> 1 then raise exception 'extend not in history'; end if;
  perform t.expect_error(format('select public.set_gift_card(%L, %L, true, %L)', s, card, (current_date + interval '11 years')::date), 'choose a valid-until date from today up to 10 years ahead');
  if not exists (select 1 from public.audit_log where action = 'gift_card_changed') then raise exception 'change not logged'; end if;
end $$;
reset role;
-- Expired: refused at the till.
do $$ begin
  alter table public.gift_cards disable trigger all;
  update public.gift_cards set valid_until = current_date - 2 where id = t.v('g_card1')::uuid;
  if (select private.gift_card_problem(g) from public.gift_cards g where id = t.v('g_card1')::uuid) <> 'expired' then raise exception 'expired card accepted'; end if;
  raise exception 'undo';
exception when others then if sqlerrm <> 'undo' then raise; end if;
end $$;
-- Cashier session, another shop and anonymous visitors can't use the back office functions.
set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000095b';
select t.expect_error(format('select public.find_gift_card_admin(%L, %L)', '95000000-0000-0000-0000-000000000095', t.v('g_code1')), 'not allowed');
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000095c'; select t.unlock_all();
select t.expect_error(format('select public.find_gift_card_admin(%L, %L)', '95000000-0000-0000-0000-000000000095', t.v('g_code1')), 'not allowed');
select t.expect_error(format('select public.set_gift_card(%L, %L, false, current_date)', '95000000-0000-0000-0000-000000000095', t.v('g_card1')), 'not allowed');
do $$ begin
  if exists (select 1 from public.gift_cards where store_id = '95000000-0000-0000-0000-000000000095') then raise exception 'outsider sees cards'; end if;
end $$;
reset role;
set role anon;
select t.expect_error(format('select public.check_gift_card(%L, %L)', 'x', 'HGC-2222-2222'), 'permission denied');
select t.expect_error(format('select public.gift_card_codes_for_sale(%L, %L)', 'x', gen_random_uuid()), 'permission denied');
reset role;
