# Harmony POS: ease-of-use and security audit

Date: 2026-12-16 · Checked: the live database, the app's code, and every screen run in a test browser at 1280×800 and 1024×700. No screenshots were taken. Nothing was changed.

## Security

### What is already right

- No secret key is in the app or in Git. The app refuses to start with a secret key, and `.env` is kept out of Git.
- Signed-out visitors can't read any table or use any action.
- Sales, payments, refunds and discounts are locked. They can only be read through actions that check who is asking.
- Staff PIN codes are stored scrambled, and nobody can read them. Full gift card and voucher codes can't be read either; only the last 4 characters show.
- Guessing PIN codes is slowed down. After 5 wrong tries, that person is locked out for 5 minutes, and the till also slows down repeated wrong codes.
- The sales chain that protects past sales from changes is unbroken: 0 broken links.
- All 58 actions that signed-in accounts can use check the PIN sign-in and the right tick. Supabase lists them as a warning, but that is how the app is built to work.

### To fix

| # | How serious | What | Fix |
|---|---|---|---|
| S1 | Medium | Supabase doesn't check new account passwords against lists of leaked passwords. | **You switch it on:** Supabase dashboard → Authentication → Passwords → "Leaked password protection". I can't change that setting. |
| S2 | Medium | Z reports (takings, counted cash, differences) can be read by any account in the shop, including the till account. Someone with technical skills at the till could read them without the Reports tick. | Lock Z reports like orders, and read them only through a checked action. |
| S3 | Low | The till account can read kitchen ticket statuses directly. That is only order ids and New/Ready, no amounts. | Lock it while doing S2. |
| S4 | Low | Gift card codes typed at the till have no limit on wrong tries. The codes are long, so guessing one is unlikely. | Slow down wrong tries the same way PIN codes are. |

## Ease of use

### What is already right

- No screen scrolls sideways at 1280 or 1024 pixels wide.
- No text is smaller than 13 px.
- Text is readable against its background everywhere except the three payment buttons (U3).
- Clearing a basket, closing the day, deleting an ingredient and removing a card reader all ask "are you sure?" first.

### To fix

| # | How serious | Where | What | Fix |
|---|---|---|---|---|
| U1 | High | Top bar on every screen | **Sign out** is small (82×33 px) and signs out at once without asking. One wrong tap logs the till out of its account (the email and password are needed to get back in) and loses the order in progress. | Ask first ("Sign out this till? You'll need the account password to sign in again."), make the button look different from everyday buttons, and keep it away from the till buttons. |
| U2 | Medium | Till | Buttons smaller than the 44 px a finger needs: Eat in / Takeaway (40 px high), Orders & refunds, End of day, Switch user, Customer screen (39 px), "No …" leave-out buttons (39 px), Cancel (32 px). | Make every till and kitchen button at least 48 px high. |
| U3 | Medium | Till | The text on **Cash / Card / Gift card** is a little too faint against its colour (4.4 : 1; at least 4.5 : 1 is needed). | Fixed by the new colours. |
| U4 | Medium | Back office | Small controls for touch: Edit links (30×32), Delete role (40×25), the Roles ticks (22×22), the ingredient "Active" box (13×13), the "Available" badge (82×24), "+ Item / + Category / + Meal deal / + Extras group" (33 px high), tabs (40 px high). | At least 44 px in the back office. |
| U5 | Low | Back office → Staff → Roles | Deleting a role doesn't ask "are you sure?". | Ask first, as ingredients do. |
| U6 | Low | Several screens | Already known: the welcome tag shows "manager" rather than the role's name; unsaved Roles ticks are lost when you switch tab; the "Finish setup" hint uses old wording; "Done — next person" is a 32 px link. | Tidy up during the restyle. |

## Suggested order

1. **You:** switch on S1 in the Supabase dashboard (2 minutes).
2. **Restyle** (Charcoal & Ember) fixes U1–U6 at the same time.
3. **A small security change** for S2–S4, applied live only after your OK.
4. **Online orders** with the pause/delay control.
