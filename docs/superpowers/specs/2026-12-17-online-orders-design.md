# Online orders, step 1: the shop side — design

## Why

KTM Smash Burger will get its own store app, built later, where customers order for **pickup** and **pay online when they
order**. When online orders come in too fast, the kitchen needs time to make the burgers properly. So someone the owner
chooses must be able to **open, delay, pause or close** online orders from the kitchen display.

This step builds everything in the shop that does not depend on the app or on the online payment company (neither is
chosen yet). The door the app comes in through, and the check that an order is really paid, come later with the app.

## Goals

- A control bar at the top of the kitchen display: Open / Delay / Pause / Close for today.
- A new role tick, **"Online orders"**. Only staff with it can change the control. Everyone on the kitchen screen sees it.
- An online status the future app can read: open or not, and the earliest pickup time.
- Pickup-slot limits, so the kitchen never gets more online orders per 15 minutes than it can make.
- A paid online order behaves correctly in the shop:
  - it shows on the kitchen display;
  - it is written into the till's books;
  - it appears on the X and Z reports under its own payment line;
  - it never touches the cash drawer.

## Non-goals (this step)

- The app itself, and the public door it will call.
- Online payment, payment checks, and money back to the customer.
- Delivery (pickup only, the user's choice), discounts, gift cards or vouchers on online orders.
- Wolt and Just Eat.

## Anti-goals

- **No door open to the internet before it is needed.** Nothing new is callable by `anon`. The function that records an
  online order is callable by no one (only by the future door).
- **No fake sales in the live books.** Online orders are proved by database tests only. There is no "send a test order"
  button on the live system.
- **Don't break the tamper-evident receipt chain** (sales hash / chain_seq) or the existing Z report totals.

## Approaches considered

1. **Everything except the public entrance** — chosen. It builds all of the shop side, and the app plugs in later. The
   cost is that no real online order can come through until the app exists.
2. Everything including an entrance now, with a server key — rejected. It guesses at how payment is confirmed, so it
   would probably be redone, and it leaves an unused door open.
3. Only the control — rejected. How an online order behaves in the shop would then be designed later, under pressure.

## What the user decided

- Payment is online in the app. The app is the shop's own store app, built later.
- Option 1 above.
- Pickup only.
- The control is in the hands of the person the owner assigns (a role tick).

## Design

### 1. The "Online orders" tick

- New permission key `online`, label **"Turn online orders on, off or delay them (kitchen screen)"**, in the till group.
  - It goes last in `private.perm_keys()` and in `src/perms.ts`, in the same order in both.
  - No existing role gets it automatically. The Owner role has every key already, so the owner hands it out on the Roles
    screen.
- Someone with `online` but not `kitchen` can still open the kitchen screen. `showsWelcome` and the welcome screen's
  Kitchen button accept either tick. The kitchen reads (`kitchen_today`, `kitchen_orders`) accept `kitchen` or `online`.

### 2. Online status (stored per shop in `settings`)

New columns:

| column | meaning | default |
|---|---|---|
| `online_mode` | `'open'`, `'delayed'`, `'paused'`, `'closed'` | `'open'` |
| `online_delay_min` | extra minutes while `delayed` (15, 30 or 45) | 0 |
| `online_paused_until` | when a pause ends | null |
| `online_closed_day` | the business day a "close for today" applies to | null |
| `online_slot_max` | most online orders per 15-minute pickup slot (1–20) | 3 |

How the status is worked out (`private.online_status(p_store) returns jsonb`):

- `paused` with `online_paused_until <= now()` counts as **open**. A pause ends by itself.
- `closed` with `online_closed_day` ≠ today's business day counts as **open**. "Close for today" ends at the business-day
  change (`settings.business_day_close`).
- `delayed` stays delayed until someone presses "Back to normal".
- It returns `{ state, delay_min, reopens_at, earliest_pickup, slot_max }`.
  - `earliest_pickup` = now + `kitchen_target_min` + `delay_min`, rounded up to the next 5 minutes.
  - When not open, `earliest_pickup` is null.

Changing it: `public.set_online_status(p_token text, p_action text, p_minutes int) returns jsonb`.

- `p_action`, with the minutes it allows:
  - `open`
  - `delay` (15, 30 or 45)
  - `pause` (15, 30 or 60)
  - `close_today`
- It needs the `online` tick, or it refuses with 'not allowed'.
- It writes an audit_log entry `online_status` with `{from, to, minutes}` and the staff member. Pressing the state that is
  already on is not logged.
- It returns the new status.

Slot limit: the owner changes `online_slot_max` in **Back office → Settings**, with its own Save. It uses a new
`public.set_online_slot_max(p_store uuid, p_max int) returns int`, which has the same owner-only guard as `save_settings`.
That keeps `save_settings`' signature unchanged. It checks 1–20 and writes an audit entry `online_slot_max` with
`{from, to}`.

### 3. The kitchen display

- `kitchen_today` also returns `online` (the status above), so it shows without an extra call. Every 15 s the screen
  already redraws the clock; the bar counts down with it.
- The bar sits at the top of the kitchen display, above the tickets:

```
ONLINE ORDERS ● Open          [Delay +15] [+30] [+45]   [Pause 15 min] [30] [60]   [Close for today]
ONLINE ORDERS ● Delayed +30   (orders ready from 19:05)                              [Back to normal]
ONLINE ORDERS ● Paused        opens 18:45 (12 min left)                              [Open now]
ONLINE ORDERS ● Closed today                                                         [Open now]
```

- Without the `online` tick the buttons are not drawn. The status line still shows.
- Colours come from the Charcoal & Ember palette:
  - open: `--ok`
  - delayed: `--mustard`
  - paused / closed: `--late`
- Buttons follow the 48 px rule.
- "Close for today" asks "Close online orders until tomorrow?" before it acts.

### 4. A paid online order (the shop side)

Recording one: `private.record_online_order(p_store uuid, p_order jsonb) returns jsonb`.

- It is callable by no role. It is tested directly in the database tests as superuser.
- `p_order` contains:
  - `customer_name` (1–40 characters)
  - `pickup_at`
  - `lines` (the same line format `create_sale` takes: items, meals with choices, extras)
  - `paid_ore`
  - `payment_ref` (the payment company's id, 1–100 characters, unique per shop)

It refuses with a clear message when:

- online orders aren't open right now;
- `pickup_at` is earlier than `earliest_pickup`, or later than the end of today's business day;
- the 15-minute slot of `pickup_at` already holds `online_slot_max` online orders;
- an item is sold out or not on the menu;
- `paid_ore` ≠ the total the database works out from today's menu prices (prices are never taken from the app);
- `payment_ref` was already used (so the same payment can't make two orders).

On success it does all of the following in one transaction:

- Creates the sale with `channel = 'online'`, `dine = 'takeaway'`, the same VAT rule as a till sale, and the next order
  number for the day (shared with the till).
- Writes one payment with `method = 'online'`, `external_ref = payment_ref`.
- Calls `private.finish_sale(…, 'paid')` so it joins the hash chain like any sale.
- Creates the kitchen ticket.
- Writes the audit entry `online_order` with `{order_no, total_ore, pickup_at}`.
- Returns `{ ok, sale_id, order_no, pickup_at }`.

Table changes:

- `sales.channel text not null default 'till' check in ('till','online')`
- `sales.customer_name text`
- `sales.pickup_at timestamptz`
- `payments` method check adds `'online'`
- `sales.staff_id` and `sales.user_id` may be null only when `channel = 'online'` (check constraint). Every existing row
  is `till`, so nothing old changes.

On the kitchen display:

- An online ticket shows an **ONLINE** tag, the customer's first name, and **"for 18:30"**.
- It is LATE when now is past `pickup_at` (not past paid time + target).
- Tickets are ordered by when they're due: till tickets by paid time + target, online tickets by pickup time.
- An online ticket whose pickup is more than `kitchen_target_min` minutes away shows dimmed, with "starts 18:20". It
  still shows, so nothing is hidden from the kitchen.
- Done and collected work as today.

On the till:

- The order list shows the ONLINE tag and the name.
- **Refunds of online orders are refused for now** with the message "Online orders are refunded through the app's
  payment company — coming with the app." Money can't go back through the till drawer for money that never went into
  it. The refund flow for online orders is designed together with the app.

Reports:

- The X report, Z report and order history get `online_in_ore` / `online_out_ore` in `methods`. The receipt shows
  "Paid online".
- Expected cash is unchanged, because it already counts `method = 'cash'` only.
- The order history filter gets "Online" next to eat-in and takeaway.

## Constraints

- Follow the existing patterns:
  - `security definer` functions with `search_path = ''`;
  - execute revoked from public and anon;
  - integer øre;
  - every change logged in `audit_log`;
  - locked order tables read only through functions.
- The function fingerprint and grant checks follow the usual live-apply procedure.
- No new function callable by `anon`. `private.record_online_order` is callable by nobody.
- Charcoal & Ember palette, 48 px tap targets, and the tap-size and contrast gate (`t-audit.cjs`) must stay green.

## Left to the builder

- Exact SQL and where each change lives; how `kitchen_today` and `x_report`/`close_day` are re-created.
- Mock data in the e2e for an online ticket and the control bar.
- Wording of minor messages not fixed above.

## Calls made by Claude (not the user's words — check them)

- Pause lengths 15/30/60 min; delay steps +15/+30/+45; "Close for today" ends at the business-day change.
- At most 3 online orders per 15-minute slot by default, changeable in Settings.
- Earliest pickup = now + kitchen prep target + delay.
- Only the customer's **name** is stored for now. Phone number and e-mail wait for the app and its privacy notice
  (GDPR).
- Online orders share the till's daily order numbers.
- Online orders can't be refunded at the till in this step.
- No role gets the Online orders tick automatically except the Owner.
