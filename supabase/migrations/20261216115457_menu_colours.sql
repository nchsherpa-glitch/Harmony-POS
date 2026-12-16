-- Menu button colours: the owner picks a background colour per category, and optionally per item,
-- from a fixed list. Empty = Automatic (category) / Same as category (item).

alter table public.menu_categories add column colour text
  check (colour in ('cobalt','navy','lime','red','orange','green','purple','grey'));
alter table public.menu_items add column colour text
  check (colour in ('cobalt','navy','lime','red','orange','green','purple','grey'));

create function private.menu_colour(p_colour text) returns text
language plpgsql immutable set search_path = '' as $$
declare v text := nullif(btrim(coalesce(p_colour, '')), '');
begin
  if v is not null and v not in ('cobalt','navy','lime','red','orange','green','purple','grey') then
    raise exception 'unknown colour';
  end if;
  return v;
end $$;

create function public.set_category_colour(p_store uuid, p_category uuid, p_colour text) returns void
language plpgsql security definer set search_path = '' as $$
declare v text;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  v := private.menu_colour(p_colour);
  update public.menu_categories set colour = v where id = p_category and store_id = p_store;
  if not found then raise exception 'category not found'; end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'category_colour', 'menu_category', p_category::text, jsonb_build_object('colour', v));
end $$;

create function public.set_item_colour(p_store uuid, p_item uuid, p_colour text) returns void
language plpgsql security definer set search_path = '' as $$
declare v text;
begin
  if not private.is_store_admin(p_store) then raise exception 'not allowed' using errcode = '42501'; end if;
  v := private.menu_colour(p_colour);
  update public.menu_items set colour = v where id = p_item and store_id = p_store;
  if not found then raise exception 'menu item not found'; end if;
  insert into public.audit_log (store_id, action, entity, entity_id, details)
  values (p_store, 'item_colour', 'menu_item', p_item::text, jsonb_build_object('colour', v));
end $$;

revoke all on function private.menu_colour(text) from public, anon, authenticated;
revoke all on function public.set_category_colour(uuid, uuid, text), public.set_item_colour(uuid, uuid, text) from public, anon;
grant execute on function public.set_category_colour(uuid, uuid, text), public.set_item_colour(uuid, uuid, text) to authenticated;
