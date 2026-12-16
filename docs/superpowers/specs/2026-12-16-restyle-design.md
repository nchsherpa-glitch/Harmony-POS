# Restyle: Charcoal & Ember — design

Date: 2026-12-16 · Shop: KTM Smash Burger · Status: approved by the owner in chat ("yea")

## Why

The owner wants the whole app restyled with the best colour combination available, and the ease-of-use audit (docs/audits/2026-12-16-ease-of-use-and-security-audit.md) found small buttons, faint payment button text, and a dangerous one-tap Sign out. The owner chose **Charcoal & Ember** out of three options. This replaces the original "cobalt blue, snow white and acid lime" rule.

## Goals

1. **Colours everywhere** (till, kitchen, back office, PIN screens, customer screen, receipts on screen):
   - Page background: warm off-white **#FAF7F2**. Cards: white, border #E7E0D6.
   - Top bars and the kitchen header: charcoal **#1C1917**, white text.
   - Main buttons (Pay, Start selling, Save…): burnt orange **#C2410C**, white text; pressed/hover **#9A3412**.
   - Secondary buttons: white, charcoal outline and text.
   - Highlights (chosen tab, chosen Eat in/Takeaway, new kitchen order flash, counts): mustard **#F2B705** with charcoal text.
   - Text **#1C1917**, quiet text **#57534E**.
   - Ready: green **#2B8A3E**. Late / danger: red **#C92A2A**; a late kitchen order also shows the word **LATE**.
   - The dark till and the customer screen use charcoal shades (#1C1917 page, #292524 panels, #44403C lines) instead of navy.
   - Menu tile colours the owner picked stay exactly as they are (including their cobalt and lime choices).
2. **Readable:** all text at least 4.5 : 1 against its background (3 : 1 for large bold text).
3. **Finger-sized:** every button on the till and kitchen screens at least 48 px high and wide; back office at least 44 px (a tick box may be small if its whole label row is the 44 px tap area).
4. **Safer:** Sign out asks first ("Sign out this till? You'll need the account password to sign in again."), looks quiet, and sits apart from the till buttons; deleting a role asks first.
5. **Small tidy-ups (U6):** the welcome tag shows the person's role name (e.g. "Cashier") instead of the level; leaving the Roles grid with unsaved ticks asks first; "Done — next person" becomes a proper button.

## Not part of this

- No layout changes beyond sizes and the Sign out position. No new fonts (the Mac's system font stays).
- No database changes. Security fixes S2–S4 are a separate change afterwards.

## Approaches considered (picked: A)

- **A. Change the shared colour names in the one style sheet, then fix sizes (picked).** Nearly all colours already come from a few shared names in `src/style.css`; renaming them to the new palette restyles every screen at once, and a handful of colours typed directly in screens are moved onto the shared names.
- **B. A switchable theme (old and new).** Rejected: the owner asked for one new look; two looks double the testing.
- **C. A ready-made design kit.** Rejected: adds a dependency and would fight the existing hand-made screens.

## How it is checked

The audit measurement (tap sizes and text contrast on every screen, no screenshots) becomes a repeatable test that must report nothing, plus all existing tests.
