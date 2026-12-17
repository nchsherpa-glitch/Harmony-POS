-- Own pictures: the lock screen picture and the menu background.
-- 1. A private storage place "looks", one folder per shop: the shop's people see its pictures, only the owner adds or deletes.
-- 2. Settings remember each picture and a tiny blurred preview of it; set_look (owner only, logged) changes them.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('looks', 'looks', false, 3145728, array['image/jpeg']);

-- The shop a picture belongs to: its first folder, when that is a shop id; anything else belongs to no shop.
create function private.look_store(p_name text) returns uuid
language sql immutable set search_path = '' as $$
  select case when (storage.foldername(p_name))[1] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
              then ((storage.foldername(p_name))[1])::uuid end
$$;
revoke all on function private.look_store(text) from public, anon;
grant execute on function private.look_store(text) to authenticated;

create policy looks_select on storage.objects for select to authenticated
  using (bucket_id = 'looks' and private.is_store_member(private.look_store(name)));
create policy looks_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'looks' and private.is_store_owner(private.look_store(name)));
create policy looks_delete on storage.objects for delete to authenticated
  using (bucket_id = 'looks' and private.is_store_owner(private.look_store(name)));

alter table public.settings
  add column lock_bg_path text, add column lock_bg_tiny text,
  add column menu_bg_path text, add column menu_bg_tiny text,
  add constraint settings_lock_bg check ((lock_bg_path is null) = (lock_bg_tiny is null)),
  add constraint settings_menu_bg check ((menu_bg_path is null) = (menu_bg_tiny is null));

-- Choose (or, with nulls, remove) the lock screen or menu picture. The picture must already be in the shop's folder
-- under a name the app makes (<shop>/<lock|menu>-<random>.jpg); the preview must be a small JPEG written into the text.
create function public.set_look(p_store uuid, p_which text, p_path text, p_tiny text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_old text;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  if not private.is_store_owner(p_store) then raise exception 'only the owner can change settings'; end if;
  if p_which is null or p_which not in ('lock', 'menu') then raise exception 'choose lock or menu'; end if;
  if (p_path is null) <> (p_tiny is null) then raise exception 'give both the picture and its preview, or neither'; end if;
  if p_path is not null then
    if p_path !~ ('^' || p_store::text || '/' || p_which || '-[a-z0-9-]{8,64}\.jpg$') then
      raise exception 'that picture is not in this shop''s folder';
    end if;
    if char_length(p_tiny) > 6000 or p_tiny !~ '^data:image/jpeg;base64,[A-Za-z0-9+/=]+$' then
      raise exception 'the preview picture is too big';
    end if;
  end if;
  insert into public.settings (store_id) values (p_store) on conflict (store_id) do nothing;
  select case p_which when 'lock' then s.lock_bg_path else s.menu_bg_path end into v_old
  from public.settings s where s.store_id = p_store for update;
  if p_which = 'lock' then
    update public.settings s set lock_bg_path = p_path, lock_bg_tiny = p_tiny, updated_at = now() where s.store_id = p_store;
  else
    update public.settings s set menu_bg_path = p_path, menu_bg_tiny = p_tiny, updated_at = now() where s.store_id = p_store;
  end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'look', 'settings', p_store::text, jsonb_build_object('which', p_which, 'from', v_old, 'to', p_path));
end $$;
revoke all on function public.set_look(uuid, text, text, text) from public, anon;
grant execute on function public.set_look(uuid, text, text, text) to authenticated;
