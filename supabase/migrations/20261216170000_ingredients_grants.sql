-- The ingredient lists get the same rights as the older tables: nothing for signed-out visitors, read-only for
-- signed-in users (rows are still limited to managers and the owner by their policies). All writes go through functions.
revoke all on table public.ingredients, public.item_ingredients, public.modifier_ingredients from anon, authenticated;
grant select on table public.ingredients, public.item_ingredients, public.modifier_ingredients to authenticated;
