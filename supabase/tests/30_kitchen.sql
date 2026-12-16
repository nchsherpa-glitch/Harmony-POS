-- Step 4 tests: kitchen ticket status. Runs after 20_sales.sql and reuses its store, ticket and paid orders.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-0000000000b4','other4@x');
insert into public.stores (id, name) values ('40000000-0000-0000-0000-000000000004','Other shop');
insert into public.store_members values ('40000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-0000000000b4','owner', now());

-- Kitchen tickets are sent as live updates.
do $$ begin
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'kitchen_tickets') then
    raise exception 'kitchen_tickets must be in the live-updates channel'; end if;
end $$;

set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000f1'; select t.unlock_all();
do $$
declare tok text := (select token from public.start_staff_session_by_code('30000000-0000-0000-0000-000000000003', '999900'));  -- Max, manager
        cashier_tok text := (select v from t.vars where k='token');
        sale uuid := (select sale_id from public.kitchen_tickets where store_id = '30000000-0000-0000-0000-000000000003' limit 1);
        n int;
begin
  if sale is null then raise exception 'expected a kitchen ticket from the sales tests'; end if;
  if (select status from public.kitchen_tickets where sale_id = sale) <> 'new' then raise exception 'a paid order starts as new'; end if;
  perform t.expect_error(format('select public.set_ticket_status(%L, %L, %L)', cashier_tok, sale, 'done'), 'only a manager can use the kitchen screen');
  perform public.set_ticket_status(tok, sale, 'done');
  if (select status from public.kitchen_tickets where sale_id = sale) <> 'done' then raise exception 'should be done'; end if;
  perform public.set_ticket_status(tok, sale, 'new');       -- undo a mis-tap
  perform public.set_ticket_status(tok, sale, 'collected');
  perform public.set_ticket_status(tok, sale, 'collected');  -- same again: no change, no extra log line
  if (select status from public.kitchen_tickets where sale_id = sale) <> 'collected' then raise exception 'should be collected'; end if;
  insert into t.vars values ('k_sale', sale);

  perform t.expect_error(format('select public.set_ticket_status(%L, %L, %L)', tok, sale, 'eaten'), 'unknown kitchen status');
  perform t.expect_error(format('select public.set_ticket_status(%L, %L, %L)', 'made-up', sale, 'done'), 'PIN sign-in has expired');
  perform t.expect_error(format('select public.set_ticket_status(%L, %L, %L)', tok, gen_random_uuid(), 'done'), 'order not found');
  -- Tables still can't be written directly.
  perform t.expect_error(format('update public.kitchen_tickets set status = %L where sale_id = %L', 'new', sale), 'permission denied');
  -- The sale itself is untouched and still frozen.
  if (select status from public.sales where id = sale) <> 'paid' then raise exception 'sale must stay paid'; end if;
end $$;
reset role;

-- Every real change is in the activity log (3: done, back to new, collected).
do $$ declare n int; begin
  select count(*) into n from public.audit_log where action = 'kitchen_status' and entity_id = (select v from t.vars where k='k_sale');
  if n <> 3 then raise exception 'expected 3 kitchen log lines, got %', n; end if;
end $$;

-- Someone from another shop can neither see nor change these tickets, even with the right ticket id.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000000b4'; select t.unlock_all();
do $$ begin
  if (select count(*) from public.kitchen_tickets) <> 0 then raise exception 'other shop must not see tickets'; end if;
  perform t.expect_error(format('select public.set_ticket_status(%L, %L, %L)', (select v from t.vars where k='token'),
    gen_random_uuid(), 'done'), 'PIN sign-in has expired');
end $$;
-- Even with their own valid PIN sign-in, they can't move the first shop's orders.
do $$ declare ss record; begin
  perform public.upsert_staff('40000000-0000-0000-0000-000000000004', null, 'Olga', t.role('40000000-0000-0000-0000-000000000004', 'manager'), '444400', true);
  perform t.unlock_all();
  select * into ss from public.start_staff_session_by_code((select store_id from public.staff where id = (select id from public.staff where display_name = 'Olga')), '444400');
  if not ss.ok then raise exception 'Olga should get a ticket'; end if;
  perform t.expect_error(format('select public.set_ticket_status(%L, %L, %L)', ss.token,
    (select v from t.vars where k='k_sale'), 'new'), 'order not found');
end $$;
reset role;

-- Not signed in: no access at all.
set role anon;
do $$ begin
  perform t.expect_error('select public.set_ticket_status(''x'', gen_random_uuid(), ''done'')', 'permission denied');
end $$;
reset role;
