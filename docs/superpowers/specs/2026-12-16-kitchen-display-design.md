# Kitchen display: timers and "Used today" — design

Date: 2026-12-16 · Shop: KTM Smash Burger · Status: approved by the owner in chat ("yes")

## Why

The owner showed a photo of another kitchen display and said "I want this on the kitchen display". The parts that fit Harmony today:

- the cooks see at a glance which orders are running late;
- a right-hand panel shows how much of each ingredient was used today, next to what was sold.

## Goals

1. **Late orders turn red.** Each order in **New** shows how long ago it was paid, as today. When that time reaches the shop's **prep target**, the card turns red ("late"). Orders in **Ready to collect** never turn red.
2. **Prep target per shop.** Default 10 minutes, allowed 1–120. It is shown in the kitchen top bar ("Target 10 min"). Anyone with the **Kitchen** tick can change it there. Each change is written to the audit log.
3. **Right panel, two parts:**
   - **Sold today:** the existing per-group counts (To make / Sold). Each group can be folded and unfolded by tapping its name. The kitchen screen remembers which groups are folded on that Mac.
   - **Used today:** for each ingredient, the amount used today, e.g. "Beef patty 42 pcs", "Cheddar 1.3 kg", "Buff sauce 840 ml".
4. The cobalt, white and lime look stays. It still needs the Kitchen tick.

## How "Used today" is counted

Everything comes from today's paid sales (the shop's business day, as "Sold today" uses), with the **current** recipes from Back office → Ingredients:

- an item or a meal choice counts its recipe amounts × its qty;
- an extra counts its extra's recipe (modifier recipe) × its qty;
- a leave-out ("No onion") subtracts that ingredient's recipe amount × its qty (matched by name, ignoring case, as food cost does);
- refunds made today subtract the same way;
- meals themselves, gift cards and items without a recipe add nothing;
- ingredients whose total is 0 or less are not shown.

Amounts show as: g under 1000, else kg with up to 2 decimals; ml under 1000, else l with up to 2 decimals; pcs with up to 1 decimal. Sorted by name.

## Not part of this (later)

- "Used / left", "Sold out", and items going sold out on the till — wait for **stock counts**.
- Time slots, Pending, Open/Rush and delay controls — wait for **online orders**.
- No change to how orders reach the kitchen or how Ready / Collected work.

## This would be a failure if

- A late order doesn't turn red, or a ready order does.
- "Used today" counts another shop's sales, yesterday's sales, unpaid orders, or ignores refunds and leave-outs.
- Someone without the Kitchen tick can read the amounts or change the target.
- Sales, receipts, Z reports or food cost change.

## Approaches considered (picked: A)

- **A. Extend the existing "today" call** (`kitchen_today`) so it also returns the target and the ingredient amounts, and add one checked function to change the target. **Picked:** one call per refresh, already checks the Kitchen tick, and sales stay locked away from the till.
- **B. Compute amounts on the Mac** from sold items and the recipe tables. Rejected: the till account can't read refunds or sale lines any more (roles locked them), and the recipe tables are admin-only.
- **C. A stored "used" counter updated at each sale.** Rejected: more moving parts, and it would be wrong whenever a recipe changes. Stock counts will decide how stock is stored.

## Decided

- Target stored as `settings.kitchen_target_min` (int, default 10, 1–120).
- `set_kitchen_target(p_token, p_minutes)`: needs Kitchen tick; audit action `kitchen_target`, details {from, to}.
- `kitchen_today` also returns `target_min` and `used: [{ingredient_id, name, unit, qty}]`.
- Late = order in New with (now − paid) ≥ target minutes. The screen's clock redraw goes from 30 s to 15 s, so red appears within 15 s.

## Left to the builder

- Exact styling of the red card, the fold arrow and the target editor, inside the existing look.
