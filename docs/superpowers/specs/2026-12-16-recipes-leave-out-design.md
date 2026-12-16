# Recipes, "leave out", and the order panel on the right: design

Date: 2026-12-16 · Shop: KTM Smash Burger · Status: approved by the owner in chat ("run with it")

## Why

- **Leave out:** guests ask for "no onion". Today the till can only *add* things. The shop's "Burger Extra" group (Cheese, Patty, Pickles, Onion, Sauce, tomato, lettuce, all at 0 kr) adds those things, so the kitchen can't tell "without onion" from "extra onion".
- **Recipes:** guests should see what goes into each burger, for allergies or to choose. They see it on the customer screen.
- **Layout:** the owner wants the order and payment panel back on the right of the till, with the menu on the left.

## Goals

1. **Recipe per item.** In Back office → Menu, the existing "Ingredients" box becomes **Recipe**: one ingredient per line. It is still shown on kitchen tickets, as today.
2. **Leave out at the till.**
   - Tapping an item that has a recipe opens one pop-up with **Extras** (added, priced, as today) and **Leave out** (one free button per recipe ingredient, e.g. "No onion").
   - The same works for a burger chosen inside a meal deal.
   - Two burgers with different leave-outs stay separate basket lines.
3. **Everyone sees what is left out:**
   - kitchen ticket: "NO onion" in red under the item;
   - the till basket, the receipt, Orders & refunds and the customer screen: "No onion".
4. **Recipes on the customer screen:**
   - The recipe shows in small text under each item as it is rung up.
   - While idle, the Welcome screen lists the burgers (items with a recipe, in menu order), each with its recipe.
5. **Layout:** the till's order panel goes on the right and the menu on the left. Colours and everything else stay as they are now.

## Not part of this

- No allergen tags, pictures or calories.
- No stock tracking of ingredients (that comes with stock counts later).
- Leaving something out never changes the price.
- The owner's "Burger Extra" group is not touched. The owner may delete it once the recipes are in.

## This would be a failure if

- A leave-out is lost on the way to the kitchen, or shows on the wrong burger.
- Someone can leave out something that isn't in the item's recipe, or the same thing twice.
- Old orders, refunds, Z reports or sales totals change. A leave-out is never counted as an item sold.

## Approaches considered (picked: A)

- **A. Leave-outs are lines of their own under the item, at 0 kr (picked).** Each one is a new line kind, `remove`, named after the ingredient. This works exactly like extras do today. Refunds, frozen sale history, receipts and kitchen tickets already handle lines under an item, so they carry leave-outs without new plumbing.
- **B. A list of left-out ingredients stored on the item's line.** Rejected: every reader (kitchen, receipt, refunds, reports) would need new code to read it, and the frozen sale history would gain a new field.
- **C. Keep using 0 kr extras named "No onion".** Rejected: the manager would have to keep two lists for every burger, and nothing ties a "No" to the burger's real recipe.

## The design

- **Recipe storage:** the existing `menu_items.ingredients` text (≤ 300 letters), one ingredient per line.
  - An ingredient is a non-empty trimmed line. Commas also separate, so a recipe typed on one line with commas still works.
  - Duplicates count once, ignoring upper/lower case.
  - The kitchen keeps showing the recipe text under items, as today, written as one comma-separated line.
- **Selling:** `create_sale` accepts `"remove": ["Onion", …]` on an item line and on a meal choice.
  - Each name must match an ingredient of that item's current recipe (ignoring case). Otherwise the till gets "that ingredient is not in the recipe any more".
  - The same ingredient twice gets "the same ingredient was left out twice".
  - At most 20 per item.
  - Each becomes a child line: `line_type 'remove'`, `name` = the recipe's spelling, qty = the item's qty, price 0.
  - They come right after the item's (or choice's) extras.
- **Reports:** `remove` lines are left out of the Z/X "items" list. Kitchen "Today" counts only items and choices, as now.
- **Refunds:** copied with their item, as children are today. They are worth 0 kr.
- **Till pop-up:**
  - The extras pop-up gains a "Leave out" section when the item has a recipe. Chips read "No <ingredient>" and toggle.
  - An item with a recipe but no extras group still opens the pop-up.
  - In the meal steps, the burger step shows the same chips for the chosen burger.
- **Display wording:**
  - Kitchen: `NO <ingredient>` in red.
  - Till basket, receipt, refund screen and customer screen: `No <ingredient>`.
- **Customer screen:**
  - The Order view's lines carry the recipe as one line (`Smashed buff patty · Cheddar · Pickles`) under the title, then the extras and leave-outs.
  - Welcome adds a "Menu" list: up to 12 items that have a recipe, in category then item order, each with name, price and recipe.

## Left to the builder

- Exact styling of the chips and the Welcome menu list, within the brand colours.
- How the recipe line is shortened if it is very long.
