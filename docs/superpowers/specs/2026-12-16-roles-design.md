# Roles the owner can change — design

## Intent

The owner (Onchu) decides what each kind of staff member may do, instead of the three fixed roles
built into the app. Trusted staff can get a little more or a little less without becoming a full
manager. For example, Pashi could see order history but not change the menu. Later, the Nepal shop
can have roles that fit its own staff.

## How it works today

Staff have one of three fixed roles (`staff.role` = cashier / manager / owner). The rules sit in about 20
places in the database and the app:

- **Cashier:** sell, take cash or gift card payments, see today's orders, close the day. Every refund and every
  close of the day needs a manager's or owner's PIN.
- **Manager:** also the whole back office (Staff, Menu, Ingredients, Discounts, Gift cards, Card reader,
  Reports, History), the kitchen screen, earlier days' orders, and approving refunds and the close of day.
- **Owner:** everything, plus Settings and making other owners.

Separate from staff roles, each Supabase **account** (the login on a device) is owner, manager or till.
The back office only opens on an owner or manager account, after a staff member with the right role
types their code. This project leaves the account roles as they are.

## Goals

- **Back office → Staff → Roles:** a grid. Down the side is what someone can do; across the top, one
  column per role.
- **Starting point:** three roles, Owner, Manager and Cashier, ticked so everything works exactly as today.
- **Owner column:** always everything and locked. It can't be renamed, deleted or unticked.
- **"+ New role":** makes a copy of Cashier's ticks under a new name, for example "Shift lead". Any
  role except Owner can be renamed or have its ticks changed. A role can be deleted only while nobody
  (active or not) has it.
- **Staff form:** each person gets one role from the list. Choosing the Owner role still requires the
  owner, as today.
- **Enforced in the database:** someone without a tick can't do the thing by any route, not only
  because a button is hidden.

## Permissions (the grid rows)

| Key | Shown as | Today: Cashier / Manager |
|-----|----------|--------------------------|
| `orders_today` | See today's orders (and reprint receipts) | ✓ / ✓ |
| `orders_past` | See earlier days' orders on the till | – / ✓ |
| `refund_self` | Give refunds without a manager's PIN | – / – |
| `approve` | Approve refunds and the close of day with their PIN | – / ✓ |
| `kitchen` | Use the kitchen screen | – / ✓ |
| `bo_menu` | Back office: Menu (items, extras, colours, sold out) | – / ✓ |
| `bo_ingredients` | Back office: Ingredients | – / ✓ |
| `bo_discounts` | Back office: Discounts and vouchers | – / ✓ |
| `bo_giftcards` | Back office: Gift cards | – / ✓ |
| `bo_card` | Back office: Card reader | – / ✓ |
| `bo_reports` | Back office: Reports and food cost | – / ✓ |
| `bo_history` | Back office: Order history | – / ✓ |
| `bo_staff` | Back office: Staff (add and edit people, give them a role) | – / ✓ |

Not in the grid, always allowed for every role: sign in, sell, take payment, close the day (with
approval), the customer screen.

Not in the grid, owner only: Settings, the Roles grid itself, giving someone the Owner role, and adding
accounts.

`refund_self` is new. Nobody has it to start with. With it, the refund screen skips the manager-PIN step, and
the refund records the person themselves as the approver.

## Rules

- **A role:** `{id, store_id, name (1–30 letters, unique in the shop, ignoring case), kind ('owner' | 'custom'), perms (set of the keys above), sort}`.
  The seeded Manager and Cashier are ordinary custom roles with their starting ticks.
- **Each staff member has exactly one role.** Existing staff move to the seeded role that matches their
  old role.
- **New shops** (bootstrap) get the same three seeded roles.
- **The back office opens** when an owner or manager account is unlocked by an active staff member whose
  role is Owner or has at least one `bo_*` tick. Each tab is shown, and each of its database actions is
  allowed, only with that tab's tick. Settings is Owner only.
- **First-time setup:** today, while the shop has no active manager or owner on its staff list, the
  owner or manager account may set things up without a code. After this change, the condition is "no
  active staff whose role is Owner or has `bo_staff`".
- **After the PIN:** if the person's role has `kitchen` or any `bo_*` tick, the till shows the welcome
  screen (Start selling, Kitchen screen, Back office). Otherwise it goes straight to selling, as for a
  cashier today.
- **Approvers:** the approver list for refunds and the close of day shows active staff whose role has
  `approve` or is Owner. The database checks the same.
- **Order data:** order rows (sales, lines, payments, discounts, refunds) are no longer readable straight
  from the tables by a signed-in device. The till reads one order through a function that checks the
  person's `orders_today`, or `orders_past` for other days. The back office (History, Reports) reads
  through the back-office checks. Anyone may always read an order they rang up themselves on the same business day, so
  the receipt right after a sale (and its gift card codes) still works without `orders_today`. This closes the note from the history project: the till account could
  read order lines directly.
- **Only the owner changes the grid.** That stops a manager with `bo_staff` from giving their own role more rights.
- **Every change to a role** (created, renamed, ticks changed, deleted) and every staff role change is
  written to the audit log.
- **Removing a tick takes effect at the next action.** A back office already open checks each action
  against the unlocking person's current role, so a removed tick blocks that tab's actions at once, and
  the tab disappears on the next screen change.

## Non-goals

- Account roles (owner, manager or till login) stay as they are.
- No per-person exceptions: rights come only from the role.
- No time-limited rights.
- Selling stays open to every role.

## Anti-goals

- **Nothing changes for anyone on day one.** The seeded roles must reproduce today's behaviour exactly.
- **The owner can never lock themselves out.**
- **No back door:** a hidden button must never be the only thing stopping someone.

## Approaches

1. **One role per person, with a tick grid and custom roles (chosen).** This matches how the owner
   thinks ("Pashi is a cashier, but a cashier who may see history"). It keeps the staff list simple
   and covers Nepal later.
2. **Edit only the three fixed roles.** Less to build, but there's no "Shift lead" or "Kitchen" role.
3. **Ticks per person instead of roles.** The most flexible, but every new person needs a full set of
   ticks and it's easy to get wrong.

The owner chose 1.

## How it's built (builder's calls, the owner did not decide these)

- **Tables and functions:** a new table `public.roles` and a column `staff.role_id`.
  - `staff.role` stays as a derived value for the code that still reads it: 'owner' for the Owner role,
    'manager' for a role with any `bo_*`, `kitchen` or `approve` tick, 'cashier' otherwise. A trigger keeps
    it in step.
  - A checker `private.staff_can(p_staff uuid, p_perm text) returns boolean` (Owner role → always true).
  - A checker `private.can_manage(p_store uuid, p_perm text) returns boolean`: the back office is
    unlocked and the unlocking staff member's role has the tick (or is Owner).
- **Each back-office write and read function** that today calls `private.is_store_admin(p_store)` calls
  `private.can_manage(p_store, '<its tab>')` instead. Owner-only functions keep their owner check.
  - The migration lists every such function with its tab key.
  - A test fails if any public function still calls `is_store_admin` without being on the owner-only list.
- **Till functions** that today check `role in ('manager','owner')` check the matching tick instead:
  - `open_back_office`: any `bo_*`.
  - `kitchen_today` and `set_ticket_status`: `kitchen`.
  - `till_orders`: `orders_today` / `orders_past`.
  - `create_refund` and `close_day` approvers: `approve`.
  - `create_refund` without a PIN: `refund_self`.
- **App:**
  - `member_role` checks in the app become checks against the person's ticks, which come back
    from the PIN sign-in as a `perms` list.
  - The Staff tab gets a Roles section (owner only) and a role picker in the staff form.
- **Lists in one place:** the permission list (key, label, order) lives in one TS module and one SQL
  function, and a test checks that they match.
