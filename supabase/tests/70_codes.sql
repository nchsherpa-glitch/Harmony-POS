-- Code sign-in tests: staff type only a 6-digit code; wrong codes pause the till; old PIN only until a code is chosen.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-0000000000e7','owner7@x'), ('00000000-0000-0000-0000-0000000000f7','till7@x'),
  ('00000000-0000-0000-0000-0000000000e8','owner8@x');
insert into public.stores (id, name) values ('70000000-0000-0000-0000-000000000007','Code Shop'), ('70000000-0000-0000-0000-000000000008','Other Code Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('70000000-0000-0000-0000-000000000007', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('70000000-0000-0000-0000-000000000007','00000000-0000-0000-0000-0000000000e7','owner', now()),
  ('70000000-0000-0000-0000-000000000007','00000000-0000-0000-0000-0000000000f7','till', now()),
  ('70000000-0000-0000-0000-000000000008','00000000-0000-0000-0000-0000000000e8','owner', now());
create function t.wrong(p_n int) returns text language plpgsql as $$
declare r text;
begin
  for i in 1..p_n loop
    r := (select reason from public.start_staff_session_by_code('70000000-0000-0000-0000-000000000007', '000000'));
  end loop;
  return r;
end $$;
grant execute on function t.wrong(int) to authenticated;
create function t.pause_left() returns interval language sql security definer as $$
  select paused_until - now() from private.code_throttle
  where store_id = '70000000-0000-0000-0000-000000000007' and user_id = '00000000-0000-0000-0000-0000000000f7' $$;
grant execute on function t.pause_left() to authenticated;

-- Owner sets up staff with codes (no staff yet, so the back office is open for first-time setup).
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e7';
do $$
declare s uuid := '70000000-0000-0000-0000-000000000007';
begin
  insert into t.vars values ('c_ann', public.upsert_staff(s, null, 'Ann7', t.role(s, 'cashier'), '111111', true));
  insert into t.vars values ('c_bo', public.upsert_staff(s, null, 'Bo7', t.role(s, 'manager'), '222222', true));
  -- Now the shop has a manager, so first-time setup is over: the back office needs a code.
  perform t.expect_error(format('select public.upsert_staff(%L, null, %L, %L, %L, true)', s, 'Ola7', t.role(s, 'owner'), '777777'), 'not allowed');
  perform t.unlock(s, 'owner');
  insert into t.vars values ('c_ola', public.upsert_staff(s, null, 'Ola7', t.role(s, 'owner'), '777777', true));
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e7';
select t.unlock('70000000-0000-0000-0000-000000000007', 'owner');
do $$
declare s uuid := '70000000-0000-0000-0000-000000000007';
begin
  if public.upsert_staff(s, null, 'Cy7', t.role(s, 'cashier'), '222222', true) is not null then raise exception 'taken code must not save'; end if;
  perform t.expect_error(format('select public.upsert_staff(%L, null, %L, %L, %L, true)', s, 'Cy7', t.role(s, 'cashier'), '1234'), 'a code is 6 numbers');
  perform t.expect_error('select code_lookup from public.staff', 'permission denied');
  perform t.expect_error('select pin_hash from public.staff', 'permission denied');
end $$;
reset role;
do $$ begin
  if not (select code_lookup is not null and pin_hash like '$2%' from public.staff where display_name = 'Ann7') then
    raise exception 'Ann7 should have a hidden code lookup and a bcrypt hash';
  end if;
  if (select code_lookup from public.staff where display_name = 'Ann7') ~ '111111' then raise exception 'code stored readable'; end if;
end $$;

-- Till: sign in by code.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f7';
do $$
declare s uuid := '70000000-0000-0000-0000-000000000007'; r record;
begin
  select * into r from public.start_staff_session_by_code(s, '111111');
  if not r.ok or r.member_name <> 'Ann7' or r.member_role <> 'cashier' or r.token is null then raise exception 'code sign-in failed: %', row_to_json(r); end if;
  perform public.x_report(r.token);
  insert into t.vars values ('c_ann_tok', r.token);
  select * into r from public.start_staff_session_by_code(s, '222222');
  if not r.ok or r.member_role <> 'manager' then raise exception 'manager code sign-in failed'; end if;
  insert into t.vars values ('c_bo_tok', r.token);
  select * into r from public.start_staff_session_by_code(s, '12a456');
  if r.ok or r.reason <> 'invalid' then raise exception 'bad-format code accepted'; end if;
end $$;
reset role;
update private.code_throttle set fails = 0;

-- Another shop's owner cannot use this shop's codes.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e8';
do $$ declare r record; begin
  select * into r from public.start_staff_session_by_code('70000000-0000-0000-0000-000000000007', '111111');
  if r.ok or r.token is not null or r.reason <> 'invalid' then raise exception 'outsider signed in with a code'; end if;
end $$;
reset role;
do $$ begin
  if exists (select 1 from private.code_throttle where user_id = '00000000-0000-0000-0000-0000000000e8') then
    raise exception 'outsider attempts must not touch the shop throttle'; end if;
end $$;

-- Wrong codes: 4 wrong then right resets; 5 wrong pauses even the right code.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f7';
do $$
declare s uuid := '70000000-0000-0000-0000-000000000007'; r record;
begin
  if t.wrong(5) <> 'invalid' then raise exception '5th wrong should still say invalid'; end if;
  select * into r from public.start_staff_session_by_code(s, '111111');
  if r.ok or r.reason <> 'paused' then raise exception 'right code during pause must be refused, got %', r.reason; end if;
  if t.pause_left() not between interval '50 seconds' and interval '1 minute' then raise exception 'first pause should be 1 minute: %', t.pause_left(); end if;
end $$;
reset role;
do $$ begin
  if (select count(*) from public.audit_log where action = 'till_paused' and store_id = '70000000-0000-0000-0000-000000000007'
      and details->>'minutes' = '1') <> 1 then raise exception 'till_paused not logged once'; end if;
  if not exists (select 1 from public.audit_log where action = 'code_failed' and store_id = '70000000-0000-0000-0000-000000000007') then
    raise exception 'code_failed not logged'; end if;
  if not exists (select 1 from public.audit_log where action = 'code_login' and store_id = '70000000-0000-0000-0000-000000000007') then
    raise exception 'code_login not logged'; end if;
end $$;
-- Escalation: 5 min, then 15 min; resets after an hour without wrong codes.
update private.code_throttle set paused_until = now() - interval '1 second';
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f7';
do $$ begin
  perform t.wrong(5);
  if t.pause_left() not between interval '4 minutes' and interval '5 minutes' then raise exception 'second pause should be 5 minutes: %', t.pause_left(); end if;
end $$;
reset role;
update private.code_throttle set paused_until = now() - interval '1 second';
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f7';
do $$ begin
  perform t.wrong(5);
  if t.pause_left() not between interval '14 minutes' and interval '15 minutes' then raise exception 'third pause should be 15 minutes: %', t.pause_left(); end if;
end $$;
reset role;
update private.code_throttle set paused_until = now() - interval '1 second', last_failed_at = now() - interval '61 minutes';
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f7';
do $$ begin
  perform t.wrong(5);
  if t.pause_left() not between interval '50 seconds' and interval '1 minute' then raise exception 'after an hour the pause should be 1 minute again: %', t.pause_left(); end if;
end $$;
reset role;
update private.code_throttle set paused_until = null, fails = 0, strikes = 0;

-- Deactivating frees the code.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e7';
do $$
declare s uuid := '70000000-0000-0000-0000-000000000007'; ann uuid := (select v from t.vars where k = 'c_ann');
begin
  perform public.upsert_staff(s, ann, 'Ann7', t.role(s, 'cashier'), null, false);
  insert into t.vars values ('c_di', public.upsert_staff(s, null, 'Di7', t.role(s, 'cashier'), '111111', true));
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f7';
do $$ declare r record; begin
  select * into r from public.start_staff_session_by_code('70000000-0000-0000-0000-000000000007', '111111');
  if not r.ok or r.member_name <> 'Di7' then raise exception 'the freed code should now be Di7: %', row_to_json(r); end if;
end $$;
reset role;

-- Old name + PIN path: only for people without a code; afterwards they choose one.
insert into public.staff (store_id, display_name, role, pin_hash)
values ('70000000-0000-0000-0000-000000000007', 'Eve7', 'cashier', extensions.crypt('4321', extensions.gen_salt('bf')));
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f7';
do $$
declare s uuid := '70000000-0000-0000-0000-000000000007'; eve uuid := (select id from public.staff where display_name = 'Eve7');
  bo uuid := (select v from t.vars where k = 'c_bo'); r record; names text;
begin
  select string_agg(display_name, ',') into names from public.staff_without_code(s);
  if names is distinct from 'Eve7' then raise exception 'staff_without_code should list only Eve7, got %', names; end if;
  select * into r from public.start_staff_session(bo, '222222');
  if r.ok or r.token is not null or r.reason <> 'use_code' then raise exception 'people with a code must use it: %', row_to_json(r); end if;
  select * into r from public.start_staff_session(eve, '4321');
  if not r.ok then raise exception 'Eve7 old PIN should work'; end if;
  if public.set_own_code(r.token, '222222') <> 'taken' then raise exception 'taken code should answer taken'; end if;
  perform t.expect_error(format('select public.set_own_code(%L, %L)', r.token, '12'), 'a code is 6 numbers');
  if public.set_own_code(r.token, '555555') <> 'ok' then raise exception 'free code should be ok'; end if;
  if exists (select 1 from public.staff_without_code(s)) then raise exception 'nobody should be without a code now'; end if;
  select * into r from public.start_staff_session_by_code(s, '555555');
  if not r.ok or r.member_name <> 'Eve7' then raise exception 'Eve7 new code should sign in'; end if;
  if not (select ok from public.verify_pin(eve, '555555')) then raise exception 'manager-style approval with a code should work'; end if;
end $$;
reset role;
do $$ begin
  if not exists (select 1 from public.audit_log where action = 'code_set' and staff_id = (select id from public.staff where display_name = 'Eve7')) then
    raise exception 'code_set not logged'; end if;
end $$;

-- ===== Back office and kitchen: managers and owners only =====
delete from private.back_office_access;
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e7';
do $$
declare s uuid := '70000000-0000-0000-0000-000000000007';
  ann text := (select token from public.start_staff_session_by_code(s, '111111'));  -- Di7, cashier (sessions belong to this account)
  bo text := (select token from public.start_staff_session_by_code(s, '222222')); c uuid; item uuid;
begin
  perform t.expect_error(format('select public.save_category(%L, null, %L, 0, true)', s, 'Food'), 'not allowed');
  perform t.expect_error(format('select public.open_back_office(%L)', ann), 'only a manager or the owner can open the back office');
  perform public.open_back_office(bo);
  c := public.save_category(s, null, 'Food', 0, true);
  item := public.save_item(s, null, c, 'Burger', 'item', 6500, true, 1, null, null);
  insert into t.vars values ('c_item', item);
  perform t.expect_error(format('select public.save_settings(%L, %L, null, null, null, null, null, 25, %L)', s, 'Code Shop', '04:00'), 'only the owner can change settings');
  perform public.close_back_office(s);
  perform t.expect_error(format('select public.save_category(%L, null, %L, 0, true)', s, 'Drinks'), 'not allowed');
  perform public.open_back_office(bo);
end $$;
reset role;
update private.back_office_access set expires_at = now() - interval '1 second';
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e7';
do $$
declare s uuid := '70000000-0000-0000-0000-000000000007'; r record;
begin
  perform t.expect_error(format('select public.save_category(%L, null, %L, 0, true)', s, 'Drinks'), 'not allowed');
  select * into r from public.start_staff_session_by_code(s, '777777');
  perform public.open_back_office(r.token);
  perform public.save_settings(s, 'Code Shop', null, null, null, null, null, 25, '04:00');
end $$;
reset role;
do $$ begin
  if not exists (select 1 from public.audit_log where action = 'back_office_opened' and store_id = '70000000-0000-0000-0000-000000000007') then
    raise exception 'back_office_opened not logged'; end if;
  if not exists (select 1 from public.audit_log where action = 'back_office_closed' and store_id = '70000000-0000-0000-0000-000000000007') then
    raise exception 'back_office_closed not logged'; end if;
end $$;
-- A till account (not owner/manager) stays out of the back office even with a manager code.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f7';
do $$
declare s uuid := '70000000-0000-0000-0000-000000000007'; bo text := (select v from t.vars where k = 'c_bo_tok');
  ann text; r jsonb;
begin
  perform public.open_back_office(bo);
  perform t.expect_error(format('select public.save_category(%L, null, %L, 0, true)', s, 'Hack'), 'not allowed');
  -- Kitchen: a cashier can sell but not move kitchen tickets.
  ann := (select token from public.start_staff_session_by_code(s, '111111'));  -- Di7, cashier
  r := public.create_sale(ann, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', (select v from t.vars where k = 'c_item'))));
  perform public.pay_cash(ann, (r->>'sale_id')::uuid, 6500);
  perform t.expect_error(format('select public.set_ticket_status(%L, %L, %L)', ann, r->>'sale_id', 'done'), 'only a manager can use the kitchen screen');
  perform public.set_ticket_status(bo, (r->>'sale_id')::uuid, 'done');
end $$;
reset role;
-- First-time setup: a shop with no staff yet lets its owner account add the first person.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e8';
select public.upsert_staff('70000000-0000-0000-0000-000000000008', null, 'First8', t.role('70000000-0000-0000-0000-000000000008', 'owner'), '808080', true) is not null as first_staff_ok;
select t.expect_error($q$select public.save_category('70000000-0000-0000-0000-000000000008', null, 'Food', 0, true)$q$, 'not allowed');
reset role;

-- ===== Review fixes =====
update private.code_throttle set fails = 0, strikes = 0, paused_until = null, last_failed_at = null;
create function t.fails(p_user uuid) returns int language sql security definer as $$
  select coalesce((select fails from private.code_throttle where store_id = '70000000-0000-0000-0000-000000000007' and user_id = p_user), 0) $$;
grant execute on function t.fails(uuid) to authenticated;
insert into public.staff (store_id, display_name, role, pin_hash)
values ('70000000-0000-0000-0000-000000000007', 'Fay7', 'cashier', extensions.crypt('4321', extensions.gen_salt('bf')));

-- "Taken" answers count as wrong codes, and only people without a code may choose their own.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f7';
do $$
declare s uuid := '70000000-0000-0000-0000-000000000007'; fay uuid := (select id from public.staff where display_name = 'Fay7');
  di text := (select token from public.start_staff_session_by_code(s, '111111')); ft text;
begin
  perform t.expect_error(format('select public.set_own_code(%L, %L)', di, '444444'), 'you already have a code');
  ft := (select token from public.start_staff_session(fay, '4321'));
  for i in 1..5 loop
    if public.set_own_code(ft, '222222') <> 'taken' then raise exception 'taken code should answer taken'; end if;
  end loop;
  if (select reason from public.start_staff_session_by_code(s, '222222')) <> 'paused' then raise exception '5 taken answers should pause the till'; end if;
  if public.set_own_code(ft, '666666') <> 'paused' then raise exception 'choosing a code is paused too'; end if;
end $$;
reset role;
update private.code_throttle set fails = 0, strikes = 0, paused_until = null, last_failed_at = null;

-- A manager setting a taken code gets no record and the attempt counts.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e7';
do $$
declare s uuid := '70000000-0000-0000-0000-000000000007';
begin
  perform public.open_back_office((select token from public.start_staff_session_by_code(s, '777777')));
  if public.upsert_staff(s, null, 'Gus7', t.role(s, 'cashier'), '222222', true) is not null then raise exception 'taken code must not create staff'; end if;
  if exists (select 1 from public.staff where display_name = 'Gus7') then raise exception 'Gus7 created'; end if;
  if t.fails('00000000-0000-0000-0000-0000000000e7') <> 1 then raise exception 'taken answer not counted: %', t.fails('00000000-0000-0000-0000-0000000000e7'); end if;
end $$;
reset role;
update private.code_throttle set fails = 0, strikes = 0, paused_until = null, last_failed_at = null;

-- A correct code in between does not wipe the wrong ones (5 wrong within 15 minutes pause).
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f7';
do $$ declare s uuid := '70000000-0000-0000-0000-000000000007'; begin
  perform t.wrong(4);
  if not (select ok from public.start_staff_session_by_code(s, '111111')) then raise exception 'right code should work'; end if;
  perform t.wrong(1);
  if (select reason from public.start_staff_session_by_code(s, '111111')) <> 'paused' then raise exception 'a right code in between must not reset the count'; end if;
end $$;
reset role;
update private.code_throttle set fails = 3, paused_until = null, last_failed_at = now() - interval '16 minutes';
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f7';
do $$ begin
  perform t.wrong(1);
  if t.fails('00000000-0000-0000-0000-0000000000f7') <> 1 then raise exception 'wrong codes older than 15 minutes should be forgotten'; end if;
end $$;
reset role;
update private.code_throttle set fails = 0, strikes = 0, paused_until = null, last_failed_at = null;

-- The unlock follows the person who opened it, and any new or ended sign-in on the till closes it.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e7';
do $$ declare s uuid := '70000000-0000-0000-0000-000000000007'; bo text; begin
  bo := (select token from public.start_staff_session_by_code(s, '222222'));
  perform public.open_back_office(bo);
  perform public.save_category(s, null, 'Sides', 0, true);
  insert into t.vars values ('c_bo_e7', bo);
end $$;
reset role;
update public.staff set role_id = t.role(store_id, 'cashier') where display_name = 'Bo7';
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e7';
select t.expect_error($q$select public.save_category('70000000-0000-0000-0000-000000000007', null, 'Dips', 0, true)$q$, 'not allowed');
reset role;
update public.staff set role_id = t.role(store_id, 'manager') where display_name = 'Bo7';
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e7';
do $$ declare s uuid := '70000000-0000-0000-0000-000000000007'; bo text; begin
  perform public.save_category(s, null, 'Dips', 0, true);
  perform public.start_staff_session_by_code(s, '111111');  -- Di7 signs in on this till
  perform t.expect_error(format('select public.save_category(%L, null, %L, 0, true)', s, 'Shakes'), 'not allowed');
  bo := (select token from public.start_staff_session_by_code(s, '222222'));
  perform public.open_back_office(bo);
  perform public.end_staff_session(bo);
  perform t.expect_error(format('select public.save_category(%L, null, %L, 0, true)', s, 'Shakes'), 'not allowed');
  -- An owner whose unlock is gone is told the back office closed, not "only the owner".
  perform t.expect_error(format('select public.save_settings(%L, %L, null, null, null, null, null, 25, %L)', s, 'Code Shop', '04:00'), 'not allowed');
  perform t.expect_error(format('select public.add_member(%L, %L, %L)', s, 'till7@x', 'till'), 'not allowed');
end $$;
reset role;

-- A shop whose owner is on the staff list only as manager still gets owner rights, until an owner staff member exists.
insert into auth.users values ('00000000-0000-0000-0000-0000000000e9','owner9@x');
insert into public.stores (id, name) values ('70000000-0000-0000-0000-000000000009','Shop Nine');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('70000000-0000-0000-0000-000000000009', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values ('70000000-0000-0000-0000-000000000009','00000000-0000-0000-0000-0000000000e9','owner', now());
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000e9';
do $$ declare s uuid := '70000000-0000-0000-0000-000000000009'; mo text; own text; begin
  perform public.upsert_staff(s, null, 'Mo9', t.role(s, 'manager'), '919191', true);
  mo := (select token from public.start_staff_session_by_code(s, '919191'));
  perform public.open_back_office(mo);
  perform public.save_settings(s, 'Shop Nine', null, null, null, null, null, 25, '04:00');
  perform public.upsert_staff(s, null, 'Own9', t.role(s, 'owner'), '929292', true);
  perform t.expect_error(format('select public.save_settings(%L, %L, null, null, null, null, null, 25, %L)', s, 'Shop 9', '04:00'), 'only the owner');
  own := (select token from public.start_staff_session_by_code(s, '929292'));
  perform public.open_back_office(own);
  perform public.save_settings(s, 'Shop 9', null, null, null, null, null, 25, '04:00');
end $$;
reset role;
