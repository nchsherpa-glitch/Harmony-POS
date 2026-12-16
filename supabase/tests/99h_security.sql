-- Security fix: Z reports only for the Reports tick (or the person who just closed/approved, at the till),
-- and wrong gift card / voucher codes slow the till down like wrong PIN codes do.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-0000000098a1','owner98a@x'), ('00000000-0000-0000-0000-0000000098a2','till98a@x');
insert into public.stores (id, name) values ('98a00000-0000-0000-0000-000000000001','Secure Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('98a00000-0000-0000-0000-000000000001', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('98a00000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000098a1','owner', now()),
  ('98a00000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000098a2','till', now());

set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000098a1';
do $$
declare s uuid := '98a00000-0000-0000-0000-000000000001';
begin
  insert into t.vars values ('sx_cash', public.upsert_staff(s, null, 'Cash98a', t.role(s, 'cashier'), '161616', true));
  insert into t.vars values ('sx_cash2', public.upsert_staff(s, null, 'Cash98b', t.role(s, 'cashier'), '262626', true));
  insert into t.vars values ('sx_mgr', public.upsert_staff(s, null, 'Mgr98a', t.role(s, 'manager'), '363636', true));
  perform t.unlock(s, 'manager');
  insert into t.vars values ('sx_item', public.save_item(s, null, public.save_category(s, null, 'Burgers', 1, true), 'Classic', 'item', 6500, true, 1, null, null));
end $$;
reset role;

-- The till closes the day; the closer and the approving manager may see that Z at the till, nobody else.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000098a2';
do $$
declare s uuid := '98a00000-0000-0000-0000-000000000001'; cash text; cash2 text; mgr text; z jsonb; j jsonb;
begin
  cash := (select token from public.start_staff_session_by_code(s, '161616'));
  cash2 := (select token from public.start_staff_session_by_code(s, '262626'));
  mgr := (select token from public.start_staff_session_by_code(s, '363636'));
  z := public.close_day(cash, 0, 0, null, t.v('sx_mgr')::uuid, '363636', 0);
  insert into t.vars values ('sx_z', z->>'z_id');
  -- Reading the table directly shows nothing to the till account.
  if exists (select 1 from public.z_reports where store_id = s) then raise exception 'till account can read Z reports'; end if;
  j := public.till_z_report(cash, (z->>'z_id')::uuid);
  if (j->>'z_no')::int <> 1 or j->>'id' <> z->>'z_id' or j->'report' is null then raise exception 'closer sees %', j; end if;
  if (public.till_z_report(mgr, (z->>'z_id')::uuid)->>'z_no')::int <> 1 then raise exception 'approver'; end if;
  perform t.expect_error(format('select public.till_z_report(%L, %L)', cash2, z->>'z_id'), 'not allowed');
  perform t.expect_error(format('select public.till_z_report(%L, %L)', cash, gen_random_uuid()), 'not allowed');
  perform t.expect_error(format('select public.till_z_report(%L, %L)', 'made-up', z->>'z_id'), 'expired');
end $$;
reset role;

-- The owner account sees Z reports only while the back office is open by someone with the Reports tick.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000098a1';
do $$
declare s uuid := '98a00000-0000-0000-0000-000000000001';
begin
  perform public.close_back_office(s);
  if exists (select 1 from public.z_reports where store_id = s) then raise exception 'closed back office can read Z reports'; end if;
  perform t.unlock(s, 'manager');
  if (select count(*) from public.z_reports where store_id = s) <> 1 then raise exception 'manager cannot read Z reports'; end if;
end $$;
reset role;

-- Wrong gift card / voucher codes: the 5th unknown code pauses lookups on this till for a minute.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000098a2';
do $$
declare s uuid := '98a00000-0000-0000-0000-000000000001'; cash text; j jsonb; i int; r jsonb;
begin
  cash := (select token from public.start_staff_session_by_code(s, '161616'));
  for i in 1..3 loop
    j := public.check_gift_card(cash, 'HGC-NOPE-000' || i);
    if j->>'reason' <> 'unknown' then raise exception 'gift %', j; end if;
  end loop;
  j := public.check_voucher(cash, 'NOPE0004');   -- vouchers count on the same counter
  if j->>'reason' <> 'unknown' then raise exception 'voucher %', j; end if;
  r := public.create_sale(cash, 'takeaway', jsonb_build_array(jsonb_build_object('item_id', t.v('sx_item'))));
  j := public.pay_giftcard(cash, (r->>'sale_id')::uuid, 'HGC-NOPE-0005');   -- 5th: paused from now
  if j->>'reason' <> 'unknown' then raise exception 'pay %', j; end if;
  perform t.expect_error(format('select public.check_gift_card(%L, %L)', cash, 'HGC-NOPE-0006'), 'too many wrong codes');
  perform t.expect_error(format('select public.check_voucher(%L, %L)', cash, 'NOPE0007'), 'too many wrong codes');
  perform t.expect_error(format('select public.pay_giftcard(%L, %L, %L)', cash, r->>'sale_id', 'HGC-NOPE-0008'), 'too many wrong codes');
  -- PIN codes have their own counter: signing in still works.
  if not (select ok from public.start_staff_session_by_code(s, '262626')) then raise exception 'PIN sign-in paused too'; end if;
end $$;
reset role;

do $$
begin
  if (select count(*) from public.audit_log where store_id = '98a00000-0000-0000-0000-000000000001' and action = 'code_lookups_paused') <> 1 then
    raise exception 'pause not logged'; end if;
  if (select details->>'minutes' from public.audit_log where store_id = '98a00000-0000-0000-0000-000000000001' and action = 'code_lookups_paused') <> '1' then
    raise exception 'pause minutes'; end if;
  -- After the minute is over, lookups work again (the pause is moved into the past here).
  update private.lookup_throttle set paused_until = now() - interval '1 second' where store_id = '98a00000-0000-0000-0000-000000000001';
end $$;
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000098a2';
do $$
declare cash text := (select token from public.start_staff_session_by_code('98a00000-0000-0000-0000-000000000001', '161616'));
begin
  if public.check_gift_card(cash, 'HGC-NOPE-0009')->>'reason' <> 'unknown' then raise exception 'still paused'; end if;
end $$;
reset role;
set role anon;
select t.expect_error('select public.till_z_report(''x'', gen_random_uuid())', 'permission denied');
reset role;
