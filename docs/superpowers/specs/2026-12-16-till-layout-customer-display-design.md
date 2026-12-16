# New till layout and customer display: design

Date: 2026-12-16 · Shop: KTM Smash Burger (Denmark) · Status: waiting for the owner's approval

## Why

- **Customer display:** customers at the counter should see their order and its price as it is rung up, so they can spot a mistake before paying. The screen also shows the shop's name while the till is idle.
- **Till layout:** the owner showed a picture of the till layout they want. The order panel is on the left, with a big Total bar and action buttons under it. The menu is a page of large coloured tiles grouped by category, with category tabs across the top. The screen is dark.
- **Shared look:** both screens use the brand colours (cobalt blue, snow white, acid lime) and look like one product.

## Goals

1. **Till layout:** the till screen gets the dark layout from the owner's picture, in brand colours. Every till feature that works today keeps working.
2. **Customer display:** a second monitor plugged into the till Mac shows the order live. It has four states: welcome, order, paying and thank you.

## Not part of this

- No database change and no new server functions.
- Nothing is added from the picture that Harmony doesn't have: no "Tray", "Save Order" or "Order Information".
- No adverts, pictures of food or loyalty sign-up on the customer screen.
- No customer screen on a separate device (iPad or tablet). The owner chose a second monitor on the till Mac.
- The kitchen screen, back office, receipts and reports keep their current look.

## This would be a failure if

- The customer screen ever shows a staff name, a staff code, a full gift card or voucher code, or a manager's approval details.
- The customer screen shows a different total from the till, or the till has to wait for the customer screen. The till must work the same whether the customer screen is open or not.
- The new layout hides a button that exists today, or makes ringing up an order take more taps.

## Approaches considered (owner picked A)

- **A. A second window on the same Mac (picked).** The till opens a window, which the owner drags onto the customer monitor. Each change goes from the till to that window inside the Mac, using the browser's built-in channel between windows of the same app.
  - It updates instantly, works offline, and needs no database change and no sign-in.
  - The catch: it only works on the till's own Mac. The future Mac app must be packaged in a way that allows a second window (noted for that later step).
- **B. Through the database.** The till saves the live basket online and the customer screen follows it the way the kitchen screen does.
  - The customer screen could then be any device.
  - Rejected because of the delay, the database change, the extra sign-in, the many saves per order, and the screen freezing whenever the internet drops.

## Part 1: The till layout

Layout in landscape. A narrow window falls back to stacking, as it does today.

```
┌──────────────── slim cobalt top bar (shop · Sign out), as today ─────────────────┐
├ ORDER PANEL (≈360px, dark) ─┬ MENU (dark) ───────────────────────────────────────┤
│ Pashi Sherpa · 11.12 14:05  │ [Burgers] [Meals] [Fries] [Drinks] [Dips] …   tabs  │
│ ┌ Eat in ┐┌ Takeaway ┐      │                                                     │
│ Order lines, scrolling:     │ Burgers                                             │
│  2 × Buff Smash  170,00     │ ┌────────┐┌────────┐┌────────┐┌────────┐           │
│     + Cheese                │ │Buff    ││Double  ││Chilli  ││Classic │           │
│     − 1 + · Discount        │ │Smash   ││Buff    ││Buff    ││Buff    │           │
│  − Staff 20%      −34,00    │ │ 85,00  ││ 120,00 ││ 95,00  ││ 85,00  │           │
│                             │ └────────┘└────────┘└────────┘└────────┘           │
│ [Gift card][Check gift card]│ Meals                                               │
│ [Discount]                  │ ┌────────┐┌────────┐                                │
│ ┌──────────── lime ───────┐ │ │…       ││…       │                                │
│ │ Total          136,00 kr│ │ └────────┘└────────┘                                │
│ │ incl. moms 27,20        │ │                                                     │
│ └─────────────────────────┘ │                                                     │
│ [ Cash ][ Card ][ Gift card]│                                                     │
│ [Orders & refunds][End of   │                                                     │
│  day][Switch user][Clear]   │                                                     │
│ [Customer screen]           │                                                     │
└─────────────────────────────┴─────────────────────────────────────────────────────┘
```

- **Colours:**
  - Background: dark navy-ink (from the existing `--ink`, #0b1a33). Panels are one step lighter.
  - Text: snow white.
  - Total bar and the main pay buttons: acid lime with dark text.
  - Menu tiles: cobalt blue with snow-white text. Each category's tiles get their own shade, taken in turn from a fixed set of cobalt/blue shades plus one lime-outline style, so the groups stand out.
  - Sold-out tiles: greyed, with "Sold out" in place of the price, and they can't be tapped (as today).
  - Error and OK messages keep their red and green meaning, adjusted to show clearly on the dark background.
- **Menu:**
  - Every category the till shows today appears on one scrolling page, in the menu's own order, each under its heading.
  - Tapping a tab scrolls to that category and highlights the tab.
  - Scrolling by hand also updates which tab is highlighted.
  - Tapping a tile does exactly what it does today: adds the item, opens the extras choice, or starts the meal steps.
- **Order panel, top to bottom:**
  1. Who is selling, plus the date and time.
  2. Eat in / Takeaway. Takeaway stays the default, as today.
  3. The order lines, which scroll on their own.
  4. Gift card, Check gift card and Discount.
  5. The lime Total bar with moms.
  6. The pay buttons: Cash, Card, Gift card.
  7. Orders & refunds, End of day, Switch user, Clear order, and the new Customer screen button.
- **What doesn't change:**
  - Every rule, message and disabled state stays the same.
  - Pop-ups (extras, meal steps, discounts, paying, gift cards) look dark to match but work the same.
  - The receipt screen keeps its white, printable look.

## Part 2: The customer display

- **Opening it:**
  - The **Customer screen** button on the till opens a separate window called "Harmony – customer screen".
  - The owner drags it onto the customer monitor and makes it full screen (the screen shows a hint on how to do this).
  - The window keeps working when staff switch user. Closing and reopening it picks up the current order at once.
- **Sign-in and privacy:**
  - The window needs no sign-in and doesn't talk to the database at all.
  - It only shows what the till sends it. The till sends only what the customer may see: the shop name, the footer text from Settings, the order lines with prices and extras, discount names and amounts, gift cards being bought as "Gift card" with their value, gift cards paid with as "Gift card ••••1234", the total, the moms, what is still to pay, and the cash given and change.
  - The till never sends staff names, codes, card or voucher codes, or anything about refunds and back-office work.
- **States the customer sees (big text, readable from a metre away):**
  1. **Welcome.** Shown while the basket is empty and nothing is being paid. Shop name large, "Velkommen · Welcome", and the receipt footer text from Settings if there is one. Cobalt background, lime accent.
  2. **Order.** Shown while the basket has items. The lines appear in the order they were added, with quantity, name, price and extras underneath. Discounts show in lime as "− Staff 20%  −34,00". At the bottom: "Total 136,00 kr." in large text and "incl. moms 27,20". The newest line is always in view, and the list scrolls if it gets long.
  3. **Paying.** Shown while a payment window is open on the till.
     - Large "To pay 136,00 kr.".
     - After each gift card: "Gift card ••••1234  −80,00" and "Still to pay 56,00 kr.".
     - For cash, once the cashier has entered the cash given: "Paid 200,00 · Change 64,00", with the change in large text.
     - For card: "Please pay on the card reader".
     - If the cashier closes or cancels the payment window, the screen goes back to the order.
  4. **Thank you.** "Tak! Thank you!", "Order #12", and the change again for cash. After 10 seconds it goes back to Welcome, or straight to the order if the cashier has started a new one.
- **Not on this screen:** Orders & refunds, end of day, the kitchen and the back office never show here. While the till is on any of those screens, the customer screen shows Welcome.
- **Language:** Danish and English side by side on the fixed words (Velkommen/Welcome, I alt/Total, Tak/Thank you). Item names show as written in the menu.

## How the two windows talk

- **Messages:** the till posts a message to a named channel every time what the customer should see changes. Each message is a full snapshot of what to show (state plus content), not a change, so a window that missed messages or was just opened is still correct.
- **Opening late:** a newly opened customer window asks for the current snapshot, and the till answers.
- **One pure function:** turns the till's basket, discounts, totals and payment state into that snapshot. It is the only place that decides what the customer may see, and it is tested on its own, including that no staff name or code ever gets into it.
- **Matching totals:** the snapshot's totals come from the same calculation the till already shows (the till's priced basket), so the two screens can't disagree.

## Testing

- **Unit tests** for the snapshot function: each state; discounts; gift card lines and payments; cash change; never any staff name, code or full gift card code; totals equal the till's.
- **Browser click-throughs** (the existing mocked test runner):
  - The till still does everything the current scenarios cover with the new layout. Existing scenarios are updated only where a button moved.
  - Category tabs scroll to their section.
  - Opening the customer screen; adding items shows them there; a gift card payment shows "still to pay"; a cash payment shows the change; Thank you, then Welcome.
  - The till works with the customer screen closed.
- **Pictures** of the new till and of each customer screen state, sent to the owner before they test on the Mac.

## Left to the builder

- Exact shades, sizes, fonts and spacing, as long as they stay within the brand colours and are easy to read.
- The channel's name and the shape of the snapshot message.
- How the customer window is served (a separate page of the same app, or the same page with a marker in its address).
- The date and time format in the order panel (Danish style, as on receipts).
