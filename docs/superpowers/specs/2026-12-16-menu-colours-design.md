# Menu button colours — design (short)

**Intent.** The owner chooses the background colour of the till's menu buttons, so staff find
things faster at a glance and the till looks like KTM Smash Burger's own. Today each category gets
one of five blue shades by its place in the list (`src/menuSections.ts`), and nobody can choose.

**Goals.**
- Each category gets a colour; every button in it uses that colour.
- One item can have its own colour to stand out (for example a new special). By default it uses
  its category's colour.
- "Automatic" (the default for categories) keeps today's blue shades, so nothing changes until
  the owner picks a colour.
- The button text is always readable: white on dark colours, black on light ones.

**Non-goals.** No free colour picker. The customer screen, receipts, kitchen screen, category
tabs and meal-deal or extras pop-ups stay as they are. Sold-out buttons keep today's grey look
whatever their colour.

**Anti-goals.** Unreadable buttons. A cashier being able to change colours.

**Colours (fixed set).** Key, colour, text:
- `cobalt` #0047ab, white
- `navy` #0b1a33, white
- `lime` #b0ff1a, black
- `red` #c62828, white
- `orange` #f57c00, black
- `green` #2e7d32, white
- `purple` #6a1b9a, white
- `grey` #546e7a, white

**Rules.**
- `menu_categories.colour` and `menu_items.colour` are text columns that may be empty, limited
  to the keys above. Empty means Automatic on a category and "Same as category" on an item.
- Button colour = the item's colour, else the category's colour, else today's automatic shade.
- Only an owner or manager with the back office unlocked can change colours. Each change goes
  into the audit log.

**Where the owner sets it.** Back office → Menu:
- The category form gets a row of swatches: Automatic plus the 8 colours.
- The item and meal-deal form gets the same swatches, with "Same as category" first.
- The selected swatch is marked, and each swatch has its name as a tooltip and accessible label.

## Approaches

1. **Per category, with an optional per-item colour (chosen).** Quick to set up and keeps the
   menu tidy, with room for a standout special.
2. **Per category only.** The simplest option, but a special can't stand out.
3. **Per item only.** The most freedom, but there's a lot to set and the menu can get busy.

The owner approved option 1, from a fixed set of 8 colours rather than a free picker, so the
text stays readable and the till looks consistent.

**How it's built (builder's calls).**
- Saving follows the existing `set_item_ingredients` pattern: two new database functions,
  `set_category_colour(p_store, p_category, p_colour)` and `set_item_colour(p_store, p_item, p_colour)`.
  The app calls them after the normal save. `save_category` and `save_item` are left unchanged.
- The till reads the new columns with the menu it already loads.
- The colour table and the "which colour does this button get" rule live in one small module
  with unit tests.
