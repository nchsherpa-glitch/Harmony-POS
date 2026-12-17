-- Own pictures: the "looks" storage place (one folder per shop) and set_look (owner only, logged).
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-0000000099c1','owner99c@x'), ('00000000-0000-0000-0000-0000000099c2','till99c@x'),
  ('00000000-0000-0000-0000-0000000099c3','mgr99c@x'), ('00000000-0000-0000-0000-0000000099c4','other99c@x');
insert into public.stores (id, name) values ('99c00000-0000-0000-0000-000000000001','Look Shop'), ('99c00000-0000-0000-0000-000000000002','Other Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values ('99c00000-0000-0000-0000-000000000001', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('99c00000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000099c1','owner', now()),
  ('99c00000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000099c2','till', now()),
  ('99c00000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000099c3','manager', now()),
  ('99c00000-0000-0000-0000-000000000002','00000000-0000-0000-0000-0000000099c4','owner', now());

-- The storage place exists, private, JPEG only, at most 3 MB.
do $$ begin
  if not exists (select 1 from storage.buckets where id = 'looks' and not public and file_size_limit = 3145728
                 and allowed_mime_types = array['image/jpeg']) then raise exception 'looks bucket'; end if;
  if private.look_store('x/y.jpg') is not null or private.look_store('lock.jpg') is not null then raise exception 'look_store bad name'; end if;
  if private.look_store('99c00000-0000-0000-0000-000000000001/lock-abcdefgh.jpg') <> '99c00000-0000-0000-0000-000000000001' then
    raise exception 'look_store good name'; end if;
end $$;

-- The owner: saves, the log, clears; every refusal.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099c1';
do $$
declare s text := '99c00000-0000-0000-0000-000000000001'; p text; tiny text := 'data:image/jpeg;base64,/9j/4AAQSkZJRg==';
begin
  p := s || '/lock-abcdef12-3456.jpg';
  perform public.set_look(s::uuid, 'lock', p, tiny);
  if (select lock_bg_path from public.settings where store_id = s::uuid) is distinct from p then raise exception 'lock not saved'; end if;
  perform public.set_look(s::uuid, 'menu', s || '/menu-abcdef12.jpg', tiny);
  perform t.expect_error(format('select public.set_look(%L, %L, %L, %L)', s, 'door', p, tiny), 'choose lock or menu');
  perform t.expect_error(format('select public.set_look(%L, %L, %L, null)', s, 'lock', p), 'give both the picture and its preview, or neither');
  perform t.expect_error(format('select public.set_look(%L, %L, null, %L)', s, 'lock', tiny), 'give both the picture and its preview, or neither');
  perform t.expect_error(format('select public.set_look(%L, %L, %L, %L)', s, 'menu', p, tiny), 'that picture is not in this shop''s folder');
  perform t.expect_error(format('select public.set_look(%L, %L, %L, %L)', s, 'lock', '99c00000-0000-0000-0000-000000000002/lock-abcdefgh.jpg', tiny),
    'that picture is not in this shop''s folder');
  perform t.expect_error(format('select public.set_look(%L, %L, %L, %L)', s, 'lock', s || '/lock-ab.jpg', tiny), 'that picture is not in this shop''s folder');
  perform t.expect_error(format('select public.set_look(%L, %L, %L, %L)', s, 'lock', s || '/../lock-abcdefgh.jpg', tiny), 'that picture is not in this shop''s folder');
  perform t.expect_error(format('select public.set_look(%L, %L, %L, %L)', s, 'lock', p, 'https://evil.example/x.jpg'), 'the preview picture is too big');
  perform t.expect_error(format('select public.set_look(%L, %L, %L, %L)', s, 'lock', p, 'data:image/jpeg;base64,' || repeat('A', 5978)), 'the preview picture is too big');
  perform public.set_look(s::uuid, 'lock', p, 'data:image/jpeg;base64,' || repeat('A', 5977));  -- exactly 6000 characters is fine
  perform public.set_look(s::uuid, 'lock', null, null);
  if (select lock_bg_path is not null or lock_bg_tiny is not null or menu_bg_path is null from public.settings where store_id = s::uuid) then
    raise exception 'clear lock'; end if;
  -- Storage: the owner may add and remove pictures in the shop's own folder only.
  insert into storage.objects (bucket_id, name) values ('looks', s || '/lock-abcdefgh.jpg');
  perform t.expect_error(format('insert into storage.objects (bucket_id, name) values (%L, %L)', 'looks', '99c00000-0000-0000-0000-000000000002/lock-abcdefgh.jpg'), 'row-level security');
  perform t.expect_error(format('insert into storage.objects (bucket_id, name) values (%L, %L)', 'looks', 'not-a-shop/lock-abcdefgh.jpg'), 'row-level security');
  perform t.expect_error(format('insert into storage.objects (bucket_id, name) values (%L, %L)', 'other', s || '/lock-abcdefgh.jpg'), 'row-level security');
  insert into storage.objects (bucket_id, name) values ('looks', s || '/menu-gone1234.jpg');
  delete from storage.objects where name = s || '/menu-gone1234.jpg';
  if exists (select 1 from storage.objects where name = s || '/menu-gone1234.jpg') then raise exception 'owner delete'; end if;
end $$;
reset role;

-- The log has the three saves and the clear (refusals are not logged).
do $$ begin
  if (select count(*) from public.audit_log where store_id = '99c00000-0000-0000-0000-000000000001' and action = 'look') <> 4 then
    raise exception 'look log %', (select count(*) from public.audit_log where store_id = '99c00000-0000-0000-0000-000000000001' and action = 'look'); end if;
  if not exists (select 1 from public.audit_log where store_id = '99c00000-0000-0000-0000-000000000001' and action = 'look'
                 and details->>'which' = 'lock' and details->>'to' is null and details->>'from' like '%/lock-%') then raise exception 'look log clear'; end if;
end $$;

-- A manager may not change pictures; the till sees the shop's pictures but may not add or delete; another shop sees nothing.
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099c3';
do $$ declare s text := '99c00000-0000-0000-0000-000000000001'; begin
  perform t.expect_error(format('select public.set_look(%L, %L, null, null)', s, 'menu'), 'only the owner can change settings');
  perform t.expect_error(format('insert into storage.objects (bucket_id, name) values (%L, %L)', 'looks', s || '/menu-mgr12345.jpg'), 'row-level security');
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099c2';
do $$ declare s text := '99c00000-0000-0000-0000-000000000001'; begin
  perform t.expect_error(format('select public.set_look(%L, %L, null, null)', s, 'menu'), 'not allowed');
  if (select count(*) from storage.objects where bucket_id = 'looks' and name like s || '/%') <> 1 then raise exception 'till sees pictures'; end if;
  if (select menu_bg_path from public.settings where store_id = s::uuid) is null then raise exception 'till reads menu picture'; end if;
  delete from storage.objects where bucket_id = 'looks';
  if (select count(*) from storage.objects where bucket_id = 'looks' and name like s || '/%') <> 1 then raise exception 'till deleted a picture'; end if;
end $$;
reset role;
set role authenticated; set test.uid = '00000000-0000-0000-0000-0000000099c4';
do $$ begin
  if exists (select 1 from storage.objects where bucket_id = 'looks') then raise exception 'other shop sees pictures'; end if;
  perform t.expect_error(format('select public.set_look(%L, %L, null, null)', '99c00000-0000-0000-0000-000000000001', 'menu'), 'not allowed');
end $$;
reset role;
do $$ begin
  if has_function_privilege('anon', 'public.set_look(uuid,text,text,text)', 'execute') then raise exception 'anon set_look'; end if;
end $$;
