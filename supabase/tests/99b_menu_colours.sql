-- Menu button colours: owner/manager sets a colour per category and per item, from a fixed list.
\set ON_ERROR_STOP 1
insert into auth.users values ('00000000-0000-0000-0000-000000000b91','ownerb91@x'), ('00000000-0000-0000-0000-000000000b92','tillb92@x');
insert into public.stores (id, name) values ('9b000000-0000-0000-0000-000000000001','Colour Shop'), ('9b000000-0000-0000-0000-000000000002','Other Shop');
insert into public.settings (store_id, tax_rate, timezone, currency) values
  ('9b000000-0000-0000-0000-000000000001', 25, 'Europe/Copenhagen', 'DKK'), ('9b000000-0000-0000-0000-000000000002', 25, 'Europe/Copenhagen', 'DKK');
insert into public.store_members values
  ('9b000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000b91','owner', now()),
  ('9b000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000b91','owner', now()),
  ('9b000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000b92','till', now());

set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000b91';
do $$
declare s uuid := '9b000000-0000-0000-0000-000000000001'; o uuid := '9b000000-0000-0000-0000-000000000002';
  c uuid; i uuid; oc uuid; oi uuid;
begin
  perform public.upsert_staff(o, null, 'MgrO', t.role(o, 'manager'), '383838', true);
  perform t.unlock(o, 'manager');
  oc := public.save_category(o, null, 'Theirs', 1, true);
  oi := public.save_item(o, null, oc, 'Their Burger', 'item', 5000, true, 1, null, null);
  perform public.upsert_staff(s, null, 'MgrB', t.role(s, 'manager'), '393939', true);
  perform t.unlock(s, 'manager');
  c := public.save_category(s, null, 'Burgers', 1, true);
  i := public.save_item(s, null, c, 'Buff Burger', 'item', 8500, true, 1, null, null);
  insert into t.vars values ('b_cat', c), ('b_item', i);

  -- New rows start empty: Automatic / Same as category.
  if (select colour from public.menu_categories where id = c) is not null or (select colour from public.menu_items where id = i) is not null then
    raise exception 'new rows should have no colour'; end if;

  perform public.set_category_colour(s, c, 'red');
  if (select colour from public.menu_categories where id = c) is distinct from 'red' then raise exception 'category colour not saved'; end if;
  perform public.set_item_colour(s, i, 'lime');
  if (select colour from public.menu_items where id = i) is distinct from 'lime' then raise exception 'item colour not saved'; end if;
  perform public.set_item_colour(s, i, null);
  if (select colour from public.menu_items where id = i) is not null then raise exception 'item colour not cleared'; end if;
  perform public.set_category_colour(s, c, '  ');
  if (select colour from public.menu_categories where id = c) is not null then raise exception 'blank should clear'; end if;
  perform public.set_category_colour(s, c, 'red');

  -- Audit.
  if (select count(*) from public.audit_log where store_id = s and action = 'category_colour' and entity_id = c::text) <> 3 then raise exception 'category audit missing'; end if;
  if (select count(*) from public.audit_log where store_id = s and action = 'item_colour' and entity_id = i::text) <> 2 then raise exception 'item audit missing'; end if;
  if (select details->>'colour' from public.audit_log where action = 'item_colour' and entity_id = i::text order by created_at desc, id desc limit 1) is not null then
    raise exception 'audit should record the cleared colour'; end if;

  -- Errors.
  perform t.expect_error(format('select public.set_category_colour(%L, %L, %L)', s, c, 'pink'), 'unknown colour');
  perform t.expect_error(format('select public.set_item_colour(%L, %L, %L)', s, i, 'Red'), 'unknown colour');
  perform t.expect_error(format('select public.set_category_colour(%L, %L, %L)', s, oc, 'red'), 'category not found');
  perform t.expect_error(format('select public.set_item_colour(%L, %L, %L)', s, oi, 'red'), 'menu item not found');
  if (select colour from public.menu_categories where id = oc) is not null or (select colour from public.menu_items where id = oi) is not null then
    raise exception 'other shop changed'; end if;

  -- Every colour in the list is accepted.
  perform public.set_item_colour(s, i, k) from unnest(array['cobalt','navy','lime','red','orange','green','purple','grey']) k;
  perform public.set_item_colour(s, i, null);
end $$;
reset role;

-- The till account can read colours but not change them.
set role authenticated; set test.uid = '00000000-0000-0000-0000-000000000b92';
do $$
begin
  if (select colour from public.menu_categories where id = t.v('b_cat')::uuid) is distinct from 'red' then raise exception 'till cannot read colour'; end if;
  perform t.expect_error(format('select public.set_category_colour(%L, %L, %L)', '9b000000-0000-0000-0000-000000000001', t.v('b_cat'), 'navy'), 'not allowed');
  perform t.expect_error(format('select public.set_item_colour(%L, %L, %L)', '9b000000-0000-0000-0000-000000000001', t.v('b_item'), 'navy'), 'not allowed');
end $$;
reset role;

do $$
begin
  if not has_column_privilege('authenticated', 'public.menu_categories', 'colour', 'select')
     or not has_column_privilege('authenticated', 'public.menu_items', 'colour', 'select') then raise exception 'colour not readable'; end if;
  if has_function_privilege('anon', 'public.set_category_colour(uuid,uuid,text)', 'execute')
     or has_function_privilege('anon', 'public.set_item_colour(uuid,uuid,text)', 'execute') then raise exception 'anon can set colours'; end if;
end $$;
