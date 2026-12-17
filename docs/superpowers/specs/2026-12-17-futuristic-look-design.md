# Futuristic look — design

**Why:** the owner wants Harmony POS to feel modern and fast ("futuristic"), and to make it theirs with their own pictures on the lock screen and behind the menu.

**Goals**
- A dark, glassy look across the whole app: frosted-glass panels, soft glows, smooth motion; Ember orange stays the accent glow.
- Feel instant: taps show their result at once; loading shows shapes, not words; long waits show a moving bar.
- The owner picks a lock-screen picture and a menu-background picture.

**Non-goals:** new till features; stock counts (done in another app); changing who may do what.

**Anti-goals:** anything harder to read or slower to use at a busy counter. Text stays ≥ 4.5:1 contrast on any picture; buttons stay ≥ 44 px; motion is switched off when the Mac asks for reduced motion.

## Approaches
- **Glass theme over the existing app (chosen):** new colour variables and CSS, small shared helpers for the six patterns, one storage place for pictures. Builds on what exists; every test keeps working.
- Rewrite in a UI framework with an animation library: weeks of work, risk to a working till; no.
- Only add the patterns, keep today's look: misses "must look futuristic".

## The look
- Dark background (near-black with a faint ember-tinted gradient), panels as frosted glass (`backdrop-filter: blur`) with a thin light edge; primary buttons glow ember; the selected item / tab glows mustard.
- Numbers (prices, totals, clock) use tabular figures; system fonts only (works offline).
- Motion: short (150–250 ms) fades and lifts; none when `prefers-reduced-motion`.
- Applies to every screen: sign-in, lock screen, till, kitchen, back office, customer display, receipts on screen. Printing stays black on white.

## The six patterns
1. **Instant taps (optimistic):** sold out on/off and show/hide (back office Menu), kitchen Ready / back, role ticks already local. The change shows at once; if the database says no, it flips back and a message explains.
2. **Skeleton screens:** every "Loading…" text (13 places) becomes grey shimmering shapes the size of what is coming (lines, table rows, tiles).
3. **Blurry preview:** a picture first shows as a tiny blurred version (stored with the setting, so it is there at once), then fades to the sharp picture when loaded.
4. **Cheating bar:** a thin moving bar that eases toward ~90 % while waiting and jumps to 100 % when done. Used for picture uploads, waiting for the card reader, closing the day (Z report), and any page load over ~0.4 s.
5. **Early upload:** choosing a picture starts the upload at once (shrunk on the Mac first); Save is ready by the time the owner has looked at the preview. A picture chosen but not saved is deleted again.
6. **Busy search:** search as you type. Till: a search box above the menu buttons filters items from every category instantly. Back office Menu, Ingredients and Staff: same instant filter. Order history: order number / item search runs as you type (short pause first), with a small spinner in the box while it searches.

## Own pictures
- **Settings → Look** (owner only): "Lock screen picture" and "Menu background", each with Choose picture / Remove, a preview, and the upload bar.
- Lock screen: the picture fills the screen, a large clock and date, the PIN pad on frosted glass. No picture → the dark gradient.
- Menu background: behind the item buttons on the till, dimmed (dark overlay) so buttons and prices stay readable.
- Accepted: JPEG, PNG, WebP or HEIC photos up to 15 MB; the Mac shrinks them to at most 2400 px wide JPEG before upload (≤ 3 MB) and makes a 24 px tiny version for the blurry preview.

## Database change (explained to the owner before applying)
- A private storage place "looks" for pictures, one folder per shop. Everyone signed in to the shop may see its pictures; only the owner may add or delete them.
- Settings get four columns: lock picture, lock tiny preview, menu picture, menu tiny preview.
- One function `set_look(shop, which, picture, tiny)`: owner only, checks the picture is in the shop's own folder and the tiny preview is a small image, logs the change.

## Builder's calls (mine)
- Signed picture links last 24 h and are cached for the session.
- The customer display gets the look but not the menu picture.
- The order of work: look and helpers first, then pictures, then patterns screen by screen.
