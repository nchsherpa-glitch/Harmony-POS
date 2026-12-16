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
  insert into t.vars values ('g_cash', public.upsert_staff(s, null, 'Cash95', t.role(s, 'cashier'), '151515', true));
  insert into t.vars values ('g_mgr', public.upsert_staff(s, null, 'Mgr95', t.role(s, 'manager'), '252525', true));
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

-- ===== Task 2: paying with gift cards =====
-- A paired card reader for this shop (the SumUp stand-in answers; secrets are in the Vault since 40_card).
insert into public.card_readers (store_id, sumup_reader_id, name) values ('95000000-0000-0000-0000-000000000095', 'rdr_GIFT95', 'Counter');
create function t.sell_card(p_value int) returns text language plpgsql as $$
declare r jsonb;
begin
  r := public.create_sale(t.gtok(), 'takeaway', jsonb_build_array(t.card(p_value)));
  perform public.pay_cash(t.gtok(), (r->>'sale_id')::uuid, p_value);
  return public.gift_card_codes_for_sale(t.gtok(), (r->>'sale_id')::uuid)->0->>'code';
end $$;
create function t.order(variadic p_items text[]) returns uuid language sql as $$
  select (public.create_sale(t.gtok(), 'takeaway', (select jsonb_agg(t.food(i)) from unnest(p_items) i))->>'sale_id')::uuid $$;
grant execute on function t.sell_card(int), t.order(text[]) to authenticated;

set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000095b';
do $$
declare tok text := t.gtok(); a text; b text; c text; o uuid; j jsonb; card_a uuid;
begin
  a := t.sell_card(10000);
  card_a := (public.check_gift_card(tok, a)->>'card_id')::uuid;
  -- 65 kr burger with a 100 kr card: paid, 35 kr left; the kitchen gets it.
  o := t.order('g_burger');
  j := public.pay_giftcard(tok, o, a);
  if not (j->>'ok')::boolean or (j->>'used_ore')::int <> 6500 or (j->>'balance_ore')::int <> 3500 or (j->>'still_to_pay_ore')::int <> 0 or not (j->>'paid')::boolean
    then raise exception 'first payment wrong: %', j; end if;
  if (select status from public.sales where id = o) <> 'paid' or not exists (select 1 from public.kitchen_tickets where sale_id = o) then raise exception 'not paid'; end if;
  if (select method || ':' || amount_ore || ':' || external_ref from public.payments where sale_id = o) <> 'giftcard:6500:' || card_a then raise exception 'payment row wrong'; end if;
  perform t.expect_error(format('select public.pay_giftcard(%L, %L, %L)', tok, o, a), 'this order is already paid or cancelled');

  -- 2 cokes (50 kr): the card has 35 kr; 15 kr still to pay in cash.
  o := t.order('g_coke', 'g_coke');
  j := public.pay_giftcard(tok, o, a);
  if (j->>'used_ore')::int <> 3500 or (j->>'balance_ore')::int <> 0 or (j->>'still_to_pay_ore')::int <> 1500 or (j->>'paid')::boolean then raise exception 'second payment wrong: %', j; end if;
  if (select status from public.sales where id = o) <> 'pending' then raise exception 'must still be open'; end if;
  perform t.expect_error(format('select public.pay_cash(%L, %L, 1000)', tok, o), 'the cash given is less than the total');
  if (public.pay_cash(tok, o, 2000)->>'change_ore')::int <> 500 then raise exception 'change wrong'; end if;
  if (select array_agg(method || ':' || amount_ore order by created_at, method desc) from public.payments where sale_id = o) <> array['giftcard:3500', 'cash:1500']
    then raise exception 'payments wrong'; end if;
  -- Empty now.
  o := t.order('g_coke');
  if public.pay_giftcard(tok, o, a)->>'reason' <> 'empty' then raise exception 'empty card used'; end if;
  if public.pay_giftcard(tok, o, 'HGC-2222-2222')->>'reason' <> 'unknown' then raise exception 'unknown card used'; end if;
  perform public.cancel_sale(tok, o);

  -- Two cards on one order; the same card twice is refused.
  b := t.sell_card(3000);
  c := t.sell_card(5000);
  o := t.order('g_burger');
  j := public.pay_giftcard(tok, o, b);
  if (j->>'used_ore')::int <> 3000 or (j->>'still_to_pay_ore')::int <> 3500 then raise exception 'card b wrong: %', j; end if;
  if public.pay_giftcard(tok, o, b)->>'reason' <> 'already_used' then raise exception 'same card twice'; end if;
  j := public.pay_giftcard(tok, o, c);
  if (j->>'used_ore')::int <> 3500 or (j->>'balance_ore')::int <> 1500 or not (j->>'paid')::boolean then raise exception 'card c wrong: %', j; end if;
  insert into t.vars values ('g_two_cards_sale', o), ('g_code_b', b), ('g_code_c', c), ('g_code_a', a);

  -- Cancelling an order paid partly by card puts the money back on the card.
  o := t.order('g_coke');
  j := public.pay_giftcard(tok, o, c);
  if (j->>'used_ore')::int <> 1500 or (j->>'still_to_pay_ore')::int <> 1000 then raise exception 'card c again wrong: %', j; end if;
  perform public.cancel_sale(tok, o);
  if (public.check_gift_card(tok, c)->>'balance_ore')::int is distinct from 1500 then raise exception 'cancel did not give the money back'; end if;

  -- A gift card can't be paid with a gift card.
  o := (public.create_sale(tok, 'takeaway', jsonb_build_array(t.food('g_coke'), t.card(10000)))->>'sale_id')::uuid;
  perform t.expect_error(format('select public.pay_giftcard(%L, %L, %L)', tok, o, c), 'a gift card can''t be paid with a gift card');
  perform public.cancel_sale(tok, o);

  -- At most 5 gift card payments on one order.
  o := t.order('g_burger');
  for i in 1..5 loop perform public.pay_giftcard(tok, o, t.sell_card(100)); end loop;
  perform t.expect_error(format('select public.pay_giftcard(%L, %L, %L)', tok, o, t.sell_card(100)), 'at most 5 gift card payments on one order');

  -- Card for the rest: the reader is asked for what is still to pay, not the whole order.
  perform t.sumup_says('POST', '%/readers/rdr_GIFT95/checkout', 201, '{"data":{"client_transaction_id":"ctid-gift-1"}}');
  j := public.card_start(tok, o);
  if (select amount_ore from public.card_attempts where id = (j->>'attempt_id')::uuid) <> 6000 then raise exception 'card amount wrong'; end if;
  if ((select content from t.last_call())::jsonb #>> '{total_amount,value}')::int <> 6000 then raise exception 'reader asked for the wrong amount'; end if;
  -- While the reader waits, no gift card may be used.
  perform t.expect_error(format('select public.pay_giftcard(%L, %L, %L)', tok, o, c), 'still waiting on the reader');
end $$;
reset role;
do $$ begin
  if exists (select 1 from public.sales s where s.hash is not null and s.hash <> private.sale_hash(s.id, s.status, s.finished_at, s.chain_seq, s.prev_hash))
    then raise exception 'hash mismatch'; end if;
  if (select count(*) from public.audit_log where action = 'gift_card_used') < 5 then raise exception 'uses not logged'; end if;
  if (select private.gift_card_balance(card_id) from public.gift_card_moves where kind = 'cancel' limit 1) <> 1500 then raise exception 'ledger balance wrong'; end if;
end $$;
set role anon;
select t.expect_error(format('select public.pay_giftcard(%L, %L, %L)', 'x', gen_random_uuid(), 'HGC-2222-2222'), 'permission denied');
reset role;

-- ===== Task 3: refunds and reports with gift cards =====
set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000095a';
do $$
declare s uuid := '95000000-0000-0000-0000-000000000095'; c uuid;
begin
  perform t.unlock(s, 'manager');
  c := (select id from public.menu_categories where store_id = s limit 1);
  insert into t.vars values ('g_six', public.save_item(s, null, c, 'Six', 'item', 6000, true, 3, null, null));
  insert into t.vars values ('g_four', public.save_item(s, null, c, 'Four', 'item', 4000, true, 4, null, null));
end $$;
reset role;
create function t.refund(p_sale uuid, p_lines jsonb, p_method text default 'cash') returns jsonb language sql as $$
  select public.create_refund(t.gtok(), p_sale, p_lines, 'Customer changed mind', p_method, t.v('g_mgr')::uuid, '252525') $$;
create function t.back(p_refund uuid) returns text[] language sql stable as $$
  select array_agg(p.method || ':' || coalesce(gc.code_last4, '-') || ':' || p.amount_ore order by p.method <> 'giftcard', p.amount_ore desc)
  from public.payments p left join public.gift_cards gc on gc.id::text = p.external_ref and p.method = 'giftcard'
  where p.sale_id = p_refund $$;
create function t.bal(p_code text) returns int language sql stable as $$
  select (public.check_gift_card(t.gtok(), p_code)->>'balance_ore')::int $$;
create function t.last4(p_code text) returns text language sql immutable as $$ select right(p_code, 4) $$;
grant execute on function t.refund(uuid, jsonb, text), t.back(uuid), t.bal(text), t.last4(text) to authenticated;

set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000095b';
do $$
declare tok text := t.gtok(); a text; b text; o uuid; r jsonb; n int; bc uuid; rf uuid;
begin
  -- 100 kr order paid with card A 30 + card B 50 + cash 20; refund everything: B 50, A 30, cash 20.
  a := t.sell_card(3000); b := t.sell_card(5000);
  o := t.order('g_six', 'g_four');
  perform public.pay_giftcard(tok, o, a); perform public.pay_giftcard(tok, o, b); perform public.pay_cash(tok, o, 2000);
  r := t.refund(o, '[{"line_no":1,"qty":1},{"line_no":2,"qty":1}]');
  if not (r->>'ok')::boolean or (r->>'total_ore')::int <> 10000 then raise exception 'full refund failed: %', r; end if;
  if t.back((r->>'refund_id')::uuid) <> array['giftcard:' || t.last4(b) || ':5000', 'giftcard:' || t.last4(a) || ':3000', 'cash:-:2000']
    then raise exception 'full refund went back wrong: %', t.back((r->>'refund_id')::uuid); end if;
  if t.bal(a) is distinct from 3000 or t.bal(b) is distinct from 5000 then raise exception 'cards not refilled'; end if;
  if (select vat_ore from public.sales where id = (r->>'refund_id')::uuid) <> 2000 then raise exception 'refund moms wrong'; end if;

  -- Same order, refunded in two goes: 60 kr → B 50, A 10; then 40 kr → A 20, cash 20.
  a := t.sell_card(3000); b := t.sell_card(5000);
  o := t.order('g_six', 'g_four');
  perform public.pay_giftcard(tok, o, a); perform public.pay_giftcard(tok, o, b); perform public.pay_cash(tok, o, 2000);
  r := t.refund(o, '[{"line_no":1,"qty":1}]');
  if t.back((r->>'refund_id')::uuid) <> array['giftcard:' || t.last4(b) || ':5000', 'giftcard:' || t.last4(a) || ':1000']
    then raise exception 'part refund 1 wrong: %', t.back((r->>'refund_id')::uuid); end if;
  r := t.refund(o, '[{"line_no":2,"qty":1}]');
  if t.back((r->>'refund_id')::uuid) <> array['giftcard:' || t.last4(a) || ':2000', 'cash:-:2000']
    then raise exception 'part refund 2 wrong: %', t.back((r->>'refund_id')::uuid); end if;
  if (select count(*) from public.gift_card_moves m join public.gift_cards g on g.id = m.card_id
      where m.kind = 'refund' and g.code_last4 in (t.last4(a), t.last4(b))) <> 3 then raise exception 'refund moves missing'; end if;

  -- Paid only with a gift card, money back "to card": all of it goes onto the gift card, SumUp is not asked.
  a := t.sell_card(5000);
  o := t.order('g_four');
  perform public.pay_giftcard(tok, o, a);
  n := (select count(*) from t.calls());
  r := t.refund(o, '[{"line_no":1,"qty":1}]', 'card');
  if not (r->>'ok')::boolean or t.back((r->>'refund_id')::uuid) <> array['giftcard:' || t.last4(a) || ':4000'] then raise exception 'card-method refund wrong: %', r; end if;
  if (select count(*) from t.calls()) <> n then raise exception 'SumUp asked for nothing'; end if;
  if t.bal(a) is distinct from 5000 then raise exception 'card not refilled'; end if;

  -- An unspent gift card bought for 200 kr: refunded in cash, switched off, balance 0.
  b := t.sell_card(20000);
  bc := (public.check_gift_card(tok, b)->>'card_id')::uuid;
  r := t.refund((select sold_sale_id from public.gift_cards where id = bc), '[{"line_no":1,"qty":1}]');
  rf := (r->>'refund_id')::uuid;
  if t.back(rf) <> array['cash:-:20000'] then raise exception 'card refund wrong: %', t.back(rf); end if;
  if (select vat_ore from public.sales where id = rf) <> 0 then raise exception 'gift card refund has moms'; end if;
  if public.check_gift_card(tok, b)->>'reason' <> 'off' then raise exception 'refunded card still usable'; end if;
  if (select sum(amount_ore) from public.gift_card_moves where card_id = bc) <> 0 or (select active from public.gift_cards where id = bc) then raise exception 'card not voided'; end if;
  if not exists (select 1 from public.gift_card_moves where card_id = bc and kind = 'void' and amount_ore = -20000 and sale_id = rf) then raise exception 'no void move'; end if;

  -- A gift card that has been spent can't be refunded.
  b := t.sell_card(10000);
  bc := (public.check_gift_card(tok, b)->>'card_id')::uuid;
  o := t.order('g_coke');
  perform public.pay_giftcard(tok, o, b);
  perform t.expect_error(format('select t.refund(%L, %L)', (select sold_sale_id from public.gift_cards where id = bc), '[{"line_no":1,"qty":1}]'),
    'that gift card has already been used, so it can''t be refunded');

  -- Food + gift card on one order, both refunded: moms only on the food.
  r := public.create_sale(tok, 'takeaway', jsonb_build_array(t.food('g_burger'), t.card(10000)));
  perform public.pay_cash(tok, (r->>'sale_id')::uuid, 16500);
  r := t.refund((r->>'sale_id')::uuid, '[{"line_no":1,"qty":1},{"line_no":2,"qty":1}]');
  if (select total_ore || '/' || vat_ore from public.sales where id = (r->>'refund_id')::uuid) <> '16500/1300' then raise exception 'mixed refund wrong'; end if;
end $$;

-- Reports keep gift cards apart: sales are food only, the gift card block adds up.
do $$
declare x jsonb; rep jsonb; s uuid := '95000000-0000-0000-0000-000000000095';
  food_sales int; food_refunds int; sold int; sold_n int; ref_n int; ref_amt int; redeemed int; returned int;
begin
  x := public.x_report(t.v('g_mtok')); rep := x->'report';
  select coalesce(sum(s2.total_ore - coalesce((select sum(l.line_total_ore) from public.sale_lines l where l.sale_id = s2.id and l.line_type = 'giftcard'), 0)), 0)
    into food_sales from public.sales s2 where s2.store_id = s and s2.status = 'paid' and s2.kind = 'sale';
  select coalesce(sum(s2.total_ore - coalesce((select sum(l.line_total_ore) from public.sale_lines l where l.sale_id = s2.id and l.line_type = 'giftcard'), 0)), 0)
    into food_refunds from public.sales s2 where s2.store_id = s and s2.status = 'paid' and s2.kind = 'refund';
  select count(*), coalesce(sum(l.line_total_ore), 0) into sold_n, sold from public.sale_lines l join public.sales s2 on s2.id = l.sale_id
    where s2.store_id = s and s2.status = 'paid' and s2.kind = 'sale' and l.line_type = 'giftcard';
  select count(*), coalesce(sum(l.line_total_ore), 0) into ref_n, ref_amt from public.sale_lines l join public.sales s2 on s2.id = l.sale_id
    where s2.store_id = s and s2.status = 'paid' and s2.kind = 'refund' and l.line_type = 'giftcard';
  select coalesce(sum(p.amount_ore) filter (where s2.kind = 'sale'), 0), coalesce(sum(p.amount_ore) filter (where s2.kind = 'refund'), 0)
    into redeemed, returned from public.payments p join public.sales s2 on s2.id = p.sale_id
    where s2.store_id = s and s2.status = 'paid' and p.method = 'giftcard';
  if (rep #>> '{sales,total_ore}')::int <> food_sales then raise exception 'sales not food only: % vs %', rep -> 'sales', food_sales; end if;
  if (rep #>> '{refunds,total_ore}')::int <> food_refunds then raise exception 'refunds not food only'; end if;
  if (rep ->> 'net_ore')::int <> food_sales - food_refunds then raise exception 'net wrong'; end if;
  if (rep #>> '{dine,takeaway_ore}')::int <> food_sales - food_refunds then raise exception 'dine not food only'; end if;
  if rep -> 'gift_cards' <> jsonb_build_object('sold_count', sold_n, 'sold_ore', sold, 'refunded_count', ref_n, 'refunded_ore', ref_amt,
       'redeemed_ore', redeemed, 'returned_ore', returned) then raise exception 'gift card block wrong: %', rep -> 'gift_cards'; end if;
  if (rep #>> '{methods,giftcard_in_ore}')::int <> redeemed or (rep #>> '{methods,giftcard_out_ore}')::int <> returned then raise exception 'methods wrong'; end if;
  if exists (select 1 from jsonb_array_elements(rep -> 'items') i where i ->> 'line_type' = 'giftcard') then raise exception 'gift cards in items'; end if;
  if (rep #>> '{taken,sales_ore}')::int is distinct from food_sales + sold then raise exception 'taken block wrong: %', rep -> 'taken'; end if;
  if sold_n < 5 or ref_n <> 2 or returned = 0 then raise exception 'test did not cover enough: % % %', sold_n, ref_n, returned; end if;
  if (select sum((v ->> 'net_ex_vat_ore')::int + (v ->> 'net_vat_ore')::int) from jsonb_array_elements(rep -> 'vat') v) <> food_sales - food_refunds
    then raise exception 'moms block not food only'; end if;
end $$;
reset role;
do $$ begin
  if exists (select 1 from public.sales s where s.hash is not null and s.hash <> private.sale_hash(s.id, s.status, s.finished_at, s.chain_seq, s.prev_hash))
    then raise exception 'hash mismatch after refunds'; end if;
end $$;

-- ===== Go-live: rules the mutation check showed were not pinned =====
-- A card whose order is not paid yet can't be used (its code is read directly here; the till never sees it before payment).
set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000095b';
create temp table t_unpaid (sale uuid);
grant all on t_unpaid to authenticated;
do $$ begin
  insert into t_unpaid values ((public.create_sale(t.gtok(), 'takeaway', jsonb_build_array(t.card(5000)))->>'sale_id')::uuid);
end $$;
reset role;
create temp table t_unpaid_code as select c.code from private.gift_card_codes c join public.gift_cards g on g.id = c.card_id join t_unpaid u on u.sale = g.sold_sale_id;
grant select on t_unpaid_code to authenticated;
set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000095b';
do $$
declare code text := (select code from t_unpaid_code); o uuid;
begin
  if code is null then raise exception 'test setup: no code'; end if;
  if (public.check_gift_card(t.gtok(), code)->>'reason') is distinct from 'not_paid' then raise exception 'unpaid card usable (check)'; end if;
  o := t.order('g_coke');
  if (public.pay_giftcard(t.gtok(), o, code)->>'reason') is distinct from 'not_paid' then raise exception 'unpaid card usable (pay)'; end if;
  perform public.cancel_sale(t.gtok(), o);
  perform public.cancel_sale(t.gtok(), (select sale from t_unpaid));
end $$;
reset role;


-- An order that costs nothing (100 % discount) can't take a gift card: a plain message, not a database error.
set role authenticated; set test.uid = '00000000-0000-0000-0000-00000000095a';
do $$ begin
  perform t.unlock('95000000-0000-0000-0000-000000000095', 'manager');
  insert into t.vars values ('g_free', public.save_discount('95000000-0000-0000-0000-000000000095', null, 'Free', 'percent', 100, 'order', true));
end $$;
set test.uid = '00000000-0000-0000-0000-00000000095b';
do $$
declare o uuid; code text := t.sell_card(1000);
begin
  o := (public.create_sale(t.gtok(), 'takeaway', jsonb_build_array(t.food('g_coke')),
    jsonb_build_array(jsonb_build_object('source','preset','discount_id',t.v('g_free'))))->>'sale_id')::uuid;
  perform t.expect_error(format('select public.pay_giftcard(%L, %L, %L)', t.gtok(), o, code), 'there is nothing left to pay');
  perform public.cancel_sale(t.gtok(), o);
end $$;
reset role;
