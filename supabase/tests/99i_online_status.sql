-- Online orders, the status: the Online orders tick, open / delay / pause / close for today, and the slot limit.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-0000000099a1','owner99a@x'), ('00000000-0000-0000-0000-0000000099a2','till99a@x'),
  ('00000000-0000-0000-0000-0000000099a3','mgr99a@x');
insert into public.stores (id, name) values ('99a00000-0000-0000-0000-000000000001','Online Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('99a00000-0000-0000-0000-000000000001', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('99a00000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000099a1','owner', now()),
  ('99a00000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000099a2','till', now()),
  ('99a00000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000099a3','manager', now());

create function t.ceil5(p_at timestamptz) returns timestamptz language sql immutable as $$
  select to_timestamp(ceil(extract(epoch from p_at) / 300) * 300) $$;
grant execute on function t.ceil5(timestamptz) to authenticated;

-- The owner makes a role with only the Online orders tick, and a person with it.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099a1';
do $$
declare s uuid := '99a00000-0000-0000-0000-000000000001'; r uuid;
begin
  insert into t.vars values ('on_cash', public.upsert_staff(s, null, 'Cash99', t.role(s, 'cashier'), '181818', true));
  insert into t.vars values ('on_mgr', public.upsert_staff(s, null, 'Mgr99', t.role(s, 'manager'), '282828', true));
  perform t.unlock(s, 'owner');
  r := public.save_role(s, null, 'Online lead', array['online']);
  if (select perms from public.roles where id = r) <> array['online'] then raise exception 'role perms'; end if;
  insert into t.vars values ('on_lead', public.upsert_staff(s, null, 'Lead99', r, '383838', true));
end $$;
reset role;

-- At the till: who may change it, the actions and their minutes, the log.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099a2';
do $$
declare s uuid := '99a00000-0000-0000-0000-000000000001'; lead text; cash text; j jsonb; n int; tgt int;
begin
  lead := (select token from public.start_staff_session_by_code(s, '383838'));
  cash := (select token from public.start_staff_session_by_code(s, '181818'));
  insert into t.vars values ('on_lead_tok', lead);

  -- Open by default; the kitchen screen works with only the Online orders tick.
  j := public.kitchen_today(lead);
  if j->'online'->>'state' <> 'open' or (j->'online'->>'slot_max')::int <> 3 or (j->'online'->>'delay_min')::int <> 0 then
    raise exception 'default status %', j->'online';
  end if;
  tgt := (j->>'target_min')::int;
  if (j->'online'->>'earliest_pickup')::timestamptz <> t.ceil5(now() + make_interval(mins => tgt)) then
    raise exception 'earliest pickup when open %', j->'online';
  end if;
  perform public.kitchen_orders(lead, now() - interval '1 day');

  -- Without the tick: not allowed.
  perform t.expect_error(format('select public.set_online_status(%L, %L, %s)', cash, 'pause', 30), 'not allowed');
  perform t.expect_error(format('select public.set_online_status(%L, %L, %s)', 'made-up', 'pause', 30), 'expired');

  -- Wrong minutes and actions.
  perform t.expect_error(format('select public.set_online_status(%L, %L, %s)', lead, 'delay', 20), 'choose 15, 30 or 45 minutes');
  perform t.expect_error(format('select public.set_online_status(%L, %L, %s)', lead, 'pause', 45), 'choose 15, 30 or 60 minutes');
  perform t.expect_error(format('select public.set_online_status(%L, %L, null)', lead, 'pause'), 'choose 15, 30 or 60 minutes');
  perform t.expect_error(format('select public.set_online_status(%L, %L, null)', lead, 'nonsense'), 'unknown online action');

  -- Pressing Open while open is not logged.
  j := public.set_online_status(lead, 'open', null);
  if j->>'state' <> 'open' then raise exception 'open %', j; end if;

  -- Pause 30.
  j := public.set_online_status(lead, 'pause', 30);
  if j->>'state' <> 'paused' or j->>'earliest_pickup' is not null
     or abs(extract(epoch from (j->>'reopens_at')::timestamptz - (now() + interval '30 minutes'))) > 5 then
    raise exception 'pause %', j;
  end if;

  -- Delay 30: earliest pickup moves 30 minutes on.
  j := public.set_online_status(lead, 'delay', 30);
  if j->>'state' <> 'delayed' or (j->>'delay_min')::int <> 30 or j->>'reopens_at' is not null
     or (j->>'earliest_pickup')::timestamptz <> t.ceil5(now() + make_interval(mins => tgt + 30)) then
    raise exception 'delay %', j;
  end if;

  -- Close for today.
  j := public.set_online_status(lead, 'close_today', null);
  if j->>'state' <> 'closed' or j->>'earliest_pickup' is not null then raise exception 'close %', j; end if;
  if public.kitchen_today(lead)->'online'->>'state' <> 'closed' then raise exception 'kitchen_today shows closed'; end if;

  -- Open again: delay and pause cleared.
  j := public.set_online_status(lead, 'open', null);
  if j->>'state' <> 'open' or (j->>'delay_min')::int <> 0 then raise exception 'reopen %', j; end if;
end $$;
reset role;

-- (as superuser) Online orders is the last permission key.
do $$ begin
  if (private.perm_keys())[array_length(private.perm_keys(), 1)] <> 'online' then raise exception 'online is not the last permission key'; end if;
end $$;

-- The log (as superuser): one row per real change, with from/to/minutes and the person; the repeat Open is not logged.
do $$
declare s uuid := '99a00000-0000-0000-0000-000000000001'; n int;
begin
  select count(*) into n from public.audit_log a where a.store_id = s and a.action = 'online_status';
  if n <> 4 then raise exception 'expected 4 online_status log rows, got %', n; end if;
  if not exists (select 1 from public.audit_log a where a.store_id = s and a.action = 'online_status'
                 and a.staff_id = t.v('on_lead')::uuid and a.details = '{"from":"open","to":"paused","minutes":30}'::jsonb) then
    raise exception 'pause log row %', (select jsonb_agg(details) from public.audit_log where store_id = s and action = 'online_status');
  end if;
  if has_function_privilege('anon', 'public.set_online_status(text,text,int)', 'execute')
     or has_function_privilege('anon', 'public.set_online_slot_max(uuid,int)', 'execute')
     or has_function_privilege('authenticated', 'private.online_status(uuid)', 'execute') then
    raise exception 'grants';
  end if;

  -- A pause that ran out reads as open; a close from yesterday reads as open.
  update public.settings set online_mode = 'paused', online_paused_until = now() - interval '1 minute' where store_id = s;
  if private.online_status(s)->>'state' <> 'open' or private.online_status(s)->>'earliest_pickup' is null then
    raise exception 'ended pause %', private.online_status(s);
  end if;
  update public.settings set online_mode = 'closed', online_paused_until = null,
    online_closed_day = private.business_day_at(s, now()) - 1 where store_id = s;
  if private.online_status(s)->>'state' <> 'open' then raise exception 'old close %', private.online_status(s); end if;
  update public.settings set online_closed_day = private.business_day_at(s, now()) where store_id = s;
  if private.online_status(s)->>'state' <> 'closed' then raise exception 'close today %', private.online_status(s); end if;
  update public.settings set online_mode = 'open', online_closed_day = null where store_id = s;
end $$;

-- The slot limit: only the owner, 1 to 20, logged.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099a1';
do $$
declare s uuid := '99a00000-0000-0000-0000-000000000001';
begin
  perform t.unlock(s, 'owner');
  if public.set_online_slot_max(s, 5) <> 5 then raise exception 'slot max'; end if;
  perform t.expect_error(format('select public.set_online_slot_max(%L, 0)', s), 'choose 1 to 20 orders');
  perform t.expect_error(format('select public.set_online_slot_max(%L, 21)', s), 'choose 1 to 20 orders');
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099a3';
do $$
declare s uuid := '99a00000-0000-0000-0000-000000000001';
begin
  perform t.unlock(s, 'manager');
  perform t.expect_error(format('select public.set_online_slot_max(%L, 4)', s), 'only the owner can change settings');
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099a2';
do $$
begin
  perform t.expect_error(format('select public.set_online_slot_max(%L, 4)', '99a00000-0000-0000-0000-000000000001'), 'not allowed');
end $$;
reset role;
do $$
begin
  if not exists (select 1 from public.audit_log a where a.store_id = '99a00000-0000-0000-0000-000000000001'
                 and a.action = 'online_slot_max' and a.details = '{"from":3,"to":5}'::jsonb) then
    raise exception 'slot max log';
  end if;
  if (private.online_status('99a00000-0000-0000-0000-000000000001')->>'slot_max')::int <> 5 then raise exception 'slot max in status'; end if;
  -- A new shop's Manager role does not get the Online orders tick.
  if exists (select 1 from public.roles r where r.store_id = '99a00000-0000-0000-0000-000000000001' and r.name = 'Manager'
             and 'online' = any(r.perms)) then raise exception 'manager got online'; end if;
end $$;
