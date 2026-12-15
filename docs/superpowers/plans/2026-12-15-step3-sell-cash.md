# Step 3: Sell screen + cash — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Staff take orders (items, extras, meal deals, eat in/takeaway), take cash, and get a permanent, numbered sale with an on-screen/printable receipt.
**Architecture:** A PIN now opens a server-side staff session (token). `create_sale` re-prices everything from the menu; `pay_cash` finalises the sale, chains its hash and opens a kitchen ticket. Triggers make finished sales, lines and payments unchangeable.
**Tech Stack:** Postgres (Supabase), Vite + TypeScript, Vitest, Playwright, local PostgreSQL 16.
**Spec:** docs/superpowers/specs/2026-12-15-harmony-pos-legal-till-design.md

## Global Constraints
- Øre integers; VAT = round(total × rate / (100 + rate)); rate copied onto each sale.
- Business day = local date of (now − business_day_close) in the store timezone (default Europe/Copenhagen); order numbers restart at 1 per business day.
- No UPDATE/DELETE on sales after finalising (paid or cancelled), none ever on lines/payments; enforced by triggers.
- The app never inserts into sales tables; `log_action` is no longer callable by accounts.
- One-time data change: this store's settings get tax 25, DKK, Europe/Copenhagen where still empty/zero (owner approves).

## Review Focus
- Price tampering: client sends a made-up price → server ignores it, uses the menu. Test in Task 1.
- Sold-out item or switched-off extra in an order → refused. Task 1.
- Meal missing a step, or two choices for one step → refused. Task 1.
- Cash given less than total → refused, plain message. Task 1 and Task 3.
- Expired or other account's staff ticket → refused. Task 1.

### Task 1: Database — `supabase/migrations/<version>_sales_cash.sql`, `supabase/tests/20_sales.sql`
`staff_sessions`; `start_staff_session(p_staff, p_pin) → (ok, token, member_id, member_name, member_role, reason)`; `end_staff_session(p_token)`;
`sales`, `sale_lines`, `payments`, `kitchen_tickets`, `order_counters`;
`create_sale(p_token, p_dine, p_lines jsonb) → (sale_id, order_no, total_ore, vat_ore)`; `pay_cash(p_token, p_sale, p_tendered_ore) → change_ore`; `cancel_sale(p_token, p_sale)`.
`p_lines`: `[{"item_id", "qty", "extras": [modifier_id], "choices": [{"slot_id", "item_id", "extras": [modifier_id]}]}]`.

### Task 2: Basket pricing (client mirror) — `src/basket.ts`, `tests/basket.test.ts`
`lineUnitOre(line, menu)`, `basketTotals(lines, menu, vatRate) → {total_ore, vat_ore}`, `vatFromGross(total, rate)`.

### Task 3: Screens — `src/screens/sell.ts`, `src/screens/receipt.ts`, PIN screen uses staff sessions.
Playwright: item with extras, meal with 3 steps, qty change, eat in, cash short → message, cash ok → receipt #1 with change.

### Task 4: Apply after OK, test on Mac, push.
