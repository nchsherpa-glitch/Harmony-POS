# Step 4 — Kitchen screen

Goal: a second device shows paid orders live; the kitchen marks them Ready, then Collected.

## Database (migration `kitchen`)
- `set_ticket_status(p_token, p_sale, p_status)`: needs a valid PIN sign-in (staff session); only tickets of
  the staff member's own store; status `new` | `done` | `collected` (undo allowed); each real change goes to the activity log.
  Only `kitchen_tickets` changes, so sales stay frozen.
- `kitchen_tickets` added to the `supabase_realtime` publication. Realtime only delivers rows the user may read (RLS: store members).
- Tests: `supabase/tests/30_kitchen.sql` (status flow, undo, logging, bad status, expired ticket, other shop with its own valid ticket, direct writes refused, anon refused).

## App
- PIN welcome card: **Kitchen screen** button for everyone.
- `src/screens/kitchen.ts`: columns New / Ready to collect; oldest first; Eat in / Takeaway tag; minutes waiting;
  extras bold; meal choices indented; Ready ✓, Collected, ↩ Back to new. New orders flash and ding.
  Live updates plus a safety check every 20 s; tickets paid more than 18 h ago are hidden. Stops listening when left.
- `src/kitchen.ts` pure helpers (`waitLabel`, `kitchenRows`, `newArrivals`) with unit tests; API `getKitchenTickets`,
  `setTicketStatus`, `watchKitchen`.

## Not in this step
- Showing "Ready" orders on the till or a customer display.
- Kitchen printer.
