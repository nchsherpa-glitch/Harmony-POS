# Back office layout — design

**Why:** the owner finds the back office ugly, uncategorised and cramped: nine tabs in one unordered row, every page squeezed into an 880 px column, and Roles hidden at the bottom of Staff.

**Goal:** find any page quickly and read reports comfortably. Same Charcoal & Ember colours, no database change, no feature lost.

**Non-goals:** new features, changing what any page does, changing who may see what.

## Approaches
- **Grouped side menu (chosen):** a left menu in four groups, full-width content. Scales as pages are added (stock, clock-in, charts).
- Grouped top tabs (two rows): less change, but still cramped and gets worse with every new page.
- A dashboard of tiles that opens each page: one more click every time; no.

## Design
- Left side menu, top to bottom: shop name; **Sales** (Reports, Order history); **Menu** (Menu items, Ingredients, Discounts, Gift cards); **Team** (Staff, Roles); **Shop** (Card reader, Settings); "← Back to till" at the bottom.
- Each person sees only the pages their role ticks allow (unchanged rules); a group with no visible page is hidden. Roles and Settings: owner only (same rule Settings has today).
- Roles becomes its own page; the "leave without saving?" warning still applies.
- The back office uses the full window width (up to ~1240 px). Tables stretch; forms (Settings, Card reader) stay at a readable width (~760 px).
- Settings is split into three boxes: Receipt and shop details; Tax and business day; Online orders.
- On a narrow window (< 760 px) the menu sits above the page.

## Calls left to the builder (my calls)
- The page that opens first stays Staff, as today (or the first page the person may see).
- First-time setup (no staff yet): only Staff and Roles are clickable, like Staff is today.
