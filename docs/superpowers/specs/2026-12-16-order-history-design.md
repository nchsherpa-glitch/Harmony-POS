# Order and sales history with profit — design

Approved by the owner ("run") on 2026-12-16.

## Why

The owner wants to look back over past orders and sales across any days, and see what each order earned, now that
every new sale records its food cost. Who may see what depends on the role; letting the owner change those rights is
the later "roles" project, so this work keeps the rules in one place that project can switch.

## What exists today

- Every order, refund and payment is kept for good and can't be changed (frozen tables, hash chain). Nothing new
  needs storing.
- The till's "Orders & refunds" screen shows one business day at a time; any staff member can pick any day, open a
  receipt, print it, or refund (manager code).
- `sale_lines.cost_ore` exists since the food cost change (null before it, or for items with no amounts).
- `sales`, `sale_lines`, `payments` are readable by every signed-in member account of the shop (RLS
  `is_store_member`). That includes the till account, so today the till account can read `cost_ore` directly.

## Goals

1. **Back office → History** tab (owner and managers, back office unlocked), after Reports.
   - Date range, default the last 7 business days up to today; at most one year.
   - Filters: staff member, payment method (cash / card / gift card), eat-in / takeaway, kind (sales / refunds / both),
     and an order-number search.
   - Totals at the top: number of orders, sales excl. moms, food cost, profit, margin, and how many items had no
     recorded cost.
   - The list, newest first: day, time, order no., staff, a short summary of what was in it, total, food cost, profit.
     Refunds show as negative and point to their order. Cancelled orders are not listed.
   - 50 orders per page with "Show more".
   - Open an order: its receipt with each line's food cost, the refunds against it, and "Print copy".
   - **Download**: the filtered list as a CSV file (opens in Numbers/Excel), with da-DK style numbers.
2. **Till → Orders & refunds** stays for the counter. It never shows costs. A cashier sees today only; owner and
   manager codes can still pick other days. The check runs in the database against the staff code session, not
   only in the screen.
3. **Hide food cost from the till account.** `sale_lines.cost_ore` becomes readable only through manager functions.

## Non-goals

- Changing who may do what per role (the roles project). This work keeps the "cashier = today only" rule in one
  database function the roles project can later make switchable.
- Charts (later "sales charts" project), stock counts.
- Editing or deleting past orders: never.

## Rules

- Profit = sales excl. moms − recorded food cost. Gift card sales are not food: they count in the order total but
  not in sales excl. moms or profit (as in the Food cost report).
- An order with any item without a recorded cost shows its cost and profit with a "no cost" mark; totals add only
  recorded costs and show the count of items without cost (same rule as the Food cost report).
- Days are business days (the shop's day-close time), Copenhagen time.

## Approaches considered

- **A. Manager-only database functions that do the filtering, sums and paging (chosen).** One place enforces
  who may see costs; totals are exact for any range; the till never receives cost data.
- B. The screen reads the tables directly and adds up in the browser. Simpler, but costs would have to stay readable
  by every signed-in account, and totals over a year would mean downloading every line.
- C. A stored summary table updated at each sale. Faster for huge ranges, but a second copy of the truth to keep in
  step; not needed at one shop's volume.

## Builder's calls

- Function names, the CSV columns, exact page layout, and the wording of hints, following the house style
  (cobalt / snow / lime, plain English, kr. in da-DK).
- Column-level rights for `sale_lines` (grant select on every column except `cost_ore`); every app query already
  names its columns.
- The till's day check: a token-checked function used by the till's order list; cashier asking for another day gets
  "only a manager can look at earlier days".
- Note for the owner: the till's signed-in account can still read order rows (without costs) through the database
  directly; tightening that per role belongs to the roles project.
