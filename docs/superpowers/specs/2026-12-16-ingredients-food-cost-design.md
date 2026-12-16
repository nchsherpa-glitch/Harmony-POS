# Ingredients and food cost (COGS) — design

Date: 2026-12-16 · Status: approach approved by the owner ("run with it")

## Why

The owner wants one place that says how much of each ingredient goes into each menu item, kept in sync with the rest of
the system, so that Harmony POS can show the cost of goods sold (COGS): what each burger costs to make, the margin on it,
and the food cost and gross profit of each day.

This is project 1 of 4 the owner asked for. The others, in agreed order: order and sales history (with profit), an
editable menu grid (button colours), and roles whose rights the owner can change. Stock counts (stock that goes down with
each sale, counted against reality) is step two of this project and gets its own design.

## Goals

- Back office → **Ingredients**: a list of what the shop buys, each with a name, a unit and a purchase price.
- Back office → Menu → item: the recipe becomes a list of ingredient lines with an amount each
  ("Buff mince 120 g", "Bun 1 pcs"). The item shows its cost and margin while you edit.
- Extras (modifiers) can have ingredient lines too, so "+ Cheese" adds a slice of cheddar's cost.
- Every sale stores the food cost of each line at the moment of sale. Changing a price later never changes old days.
- Back office → Reports → **Food cost** shows, for one day or a date range, net sales excl. moms, food cost, gross
  profit and margin, per day and per menu item.
- The recipe stays in sync: the guest/kitchen recipe and the "Leave out" chips come from the ingredient lines.

## Non-goals (this step)

- Stock levels, deliveries, counts and waste (step two).
- Suppliers, purchase orders, invoices.
- Changing what cashiers see: costs and margins are for managers and the owner only.

## Anti-goals

- An old sale's cost changing when an ingredient price is edited.
- A cashier seeing purchase prices or margins.
- Breaking the existing free-text recipes: items without ingredient lines keep working exactly as today.

## Decisions

- **Prices without moms.** Purchase prices are entered excluding moms (the shop gets input moms back), and margin is
  worked out against the menu price excluding moms. Example: price 85 kr. incl. 25 % = 68 kr. ex moms; cost 31,40 kr.
  → margin 54 %. The form says "price excl. moms".
- **Units.** Each ingredient is counted in g, ml or pcs. You enter how you buy it ("1 kg for 120 kr.", "1 l for 30 kr.",
  "48 pcs for 96 kr."); kg and l are turned into g and ml. Cost per unit = pack price ÷ pack size, kept as a fraction,
  rounded to whole øre only for a whole sale line.
- **Recipe sync.** When an item has ingredient lines, its recipe text (shown to guests, the kitchen and used for "Leave
  out") is made from the ingredient names in recipe order whenever the item is saved, and also when an ingredient is
  renamed. Items without lines keep their typed recipe. The Back office shows which way an item works.
- **Leave out lowers the cost.** "No Onion" takes that ingredient's cost out of that line's cost.
- **Meal deals** cost what their chosen items (and their extras) cost; the meal itself has no recipe.
- **Stored cost.** Each sale line gets `cost_ore` (cost of the whole line, all its qty), written once by `create_sale`.
  Old lines have no cost (`null`) and reports say "no cost recorded" for them, never 0 kr. Refunds copy the cost share of
  what is refunded.
- **Reports.** Food cost is shown only in Back office → Reports (manager or owner code), from a new admin-only report.
  It is not put on X/Z reports: those are stored where every till sign-in can read them, and cashiers must not see
  costs. X/Z reports stay exactly as they are. Lines with no recorded cost are counted and named ("12 items sold
  without a recorded cost") instead of counted as 0 kr.
- **Who.** Ingredients and costs are read and changed only by managers and the owner (Back office); the till never loads
  purchase prices. Deleting an ingredient that a recipe uses is refused; it can be switched off instead.

## Small calls (made by the designer, open to the owner)

- An ingredient appears at most once in one recipe; amounts are between 0,001 and 100 000 of its unit.
- A line's cost = (item cost + extras' cost − left-out ingredients' cost) × qty, rounded to whole øre once per line.
- A switched-off ingredient still counts in recipes that use it (the burger still contains it).
- Ingredient names are unique per shop (ignoring case), at most 40 letters; at most 200 ingredients, 30 lines per recipe.
- The sale uses the recipe and prices as they are when the order is saved.
- A menu item (or meal choice) with no ingredient lines has no recorded cost. An extra with no ingredient lines costs
  0 kr. (most extras today are free toppings). Meal and leave-out lines cost 0 kr. themselves; gift cards are not food.

## Approaches considered

- **A. Ingredient list + recipe lines + cost stored on each sale line (picked).** Exact per sale, history-proof, and
  step two (stock) can read the same recipe lines.
- B. Work out cost only in reports from today's prices. Rejected: changing a price would rewrite the past.
- C. A typed cost per menu item, no ingredients. Rejected: no sync with recipes, nothing for stock counts later.

## Left to the builder

Screen layout within the existing Back office style; exact table and function names; how the cost/margin line looks.
