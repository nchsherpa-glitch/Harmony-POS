# Security fix (audit S2–S4) — short design

Date: 2026-12-17 · Status: approved by the owner in chat ("yes")

- **S2 Z reports:** table reads need the back office opened by someone with the Reports tick (`can_manage(store,'bo_reports')`). At the till, `till_z_report(token, z)` lets the person who closed the day, or the approving manager, see that Z for 1 hour.
- **S3 kitchen statuses:** left as is. The kitchen screen's live updates need the till account to read ticket statuses (order id and New/Ready only); locking them would drop the kitchen to a 20-second check.
- **S4 gift card / voucher guessing:** unknown codes in `check_gift_card`, `check_voucher` and `pay_giftcard` count per shop and till account on their own counter (`private.lookup_throttle`); 5 within 15 minutes pause lookups for 1, then 5, then 15 minutes; each pause is logged (`code_lookups_paused`). Expired / used / switched-off cards don't count. PIN codes keep their own counter.
- **Approaches:** A (picked) policy change + one checked read + own counter; B a shared counter with PIN codes (rejected: a few mistyped gift codes would lock sign-in); C lock kitchen statuses too (rejected: breaks live kitchen updates).
- **Known limit:** a voucher code sent straight inside an order (not through the voucher check) is refused but not counted, because a refused order undoes everything in it. Codes are 8 random characters, and pauses still block it.
