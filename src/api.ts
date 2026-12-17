// The ONLY file that talks to Supabase.
import type { Ingredient, RecipeLine } from './cost'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'
import { readConfig } from './config'
import type { MemberRole } from './logic'

// Never add pin_hash here.
export const STAFF_COLUMNS = 'id, store_id, display_name, role, role_id, active'

export interface Staff {
  id: string
  store_id: string
  display_name: string
  /** Derived from the role: owner, manager (anything beyond the till) or cashier. */
  role: 'cashier' | 'manager' | 'owner'
  role_id: string
  active: boolean
}
/** A role the owner names and ticks permissions for (Owner: always everything). */
export interface Role { id: string; name: string; kind: 'owner' | 'custom'; perms: string[]; sort: number }
export interface Membership { store_id: string; role: MemberRole; store_name: string }
export interface PinResult {
  ok: boolean
  member_id: string | null
  member_name: string | null
  member_role: string | null
  reason: string
}


// ---------- Menu ----------
export interface Category { id: string; name: string; sort: number; active: boolean
  /** Button colour key; null = Automatic. */
  colour?: string | null }
export interface MenuItem { id: string; category_id: string; name: string; kind: 'item' | 'meal'; price_ore: number; sort: number; active: boolean
  /** Own button colour key; null = same as its category. */
  colour?: string | null
  /** What goes in it, shown on kitchen tickets ('' = nothing written). */
  ingredients?: string }
export interface ExtrasGroup { id: string; name: string; max_select: number | null; sort: number; active: boolean }
export interface Extra { id: string; group_id: string; name: string; price_ore: number; sort: number; active: boolean }
export interface ItemGroupLink { item_id: string; group_id: string; sort: number }
export interface MealSlot { id: string; meal_item_id: string; name: string; sort: number }
export interface MealSlotOption { slot_id: string; item_id: string; price_ore: number; sort: number }
export interface Menu {
  categories: Category[]; items: MenuItem[]; groups: ExtrasGroup[]; extras: Extra[]
  links: ItemGroupLink[]; slots: MealSlot[]; options: MealSlotOption[]
}
export interface ItemDraft {
  id: string | null; category_id: string; name: string; kind: 'item' | 'meal'; price_ore: number; active: boolean; sort: number
  group_ids: string[]; slots: { name: string; options: { item_id: string; price_ore: number }[] }[]
  /** Leave out to keep what is there (meal deals have none). */
  ingredients?: string
  /** Ingredient lines: with lines they make the recipe text; [] removes them and the typed text is used. */
  recipe?: RecipeLine[]
  /** Own button colour key; null = same as category. Leave out to keep what is there. */
  colour?: string | null
}
export interface CostReport {
  from: string; to: string; net_ex_vat_ore: number; cost_ore: number; gross_profit_ore: number; missing_lines: number
  days: { business_day: string; net_ex_vat_ore: number; cost_ore: number }[]
  items: { name: string; qty: number; cost_ore: number; missing: boolean }[]
}
export interface ExtraDraft { id: string | null; name: string; price_ore: number; active: boolean }

const MENU_TABLES: [keyof Menu, string, string][] = [
  ['categories', 'menu_categories', 'id, name, sort, active, colour'],
  ['items', 'menu_items', 'id, category_id, name, kind, price_ore, sort, active, ingredients, colour'],
  ['groups', 'modifier_groups', 'id, name, max_select, sort, active'],
  ['extras', 'modifiers', 'id, group_id, name, price_ore, sort, active'],
  ['links', 'item_modifier_groups', 'item_id, group_id, sort'],
  ['slots', 'meal_slots', 'id, meal_item_id, name, sort'],
  ['options', 'meal_slot_options', 'slot_id, item_id, price_ore, sort'],
]

// ---------- Selling ----------
export interface StaffSession { ok: boolean; token: string | null; member_id: string | null; member_name: string | null; member_role: string | null; reason: string
  /** What this person's role may do (see src/perms.ts); null when the sign-in failed. */
  member_perms?: string[] | null }
export interface StoreSettings {
  tax_rate: number; currency: string | null; receipt_header: string | null; receipt_footer: string | null
  address: string | null; cvr: string | null; phone: string | null; business_day_close: string; timezone: string | null
  /** Most online orders per 15-minute pickup slot. */
  online_slot_max: number
  /** Own pictures: where each is stored, and its tiny blurred preview (a data URL). */
  lock_bg_path: string | null; lock_bg_tiny: string | null; menu_bg_path: string | null; menu_bg_tiny: string | null
}
export interface SettingsDraft {
  name: string; address: string; cvr: string; phone: string; header: string; footer: string; tax_rate: number; day_close: string
}
export interface CreatedSale { sale_id: string; order_no: number; total_ore: number; vat_ore: number; discount_ore?: number }
export type DiscountKind = 'percent' | 'amount'
export interface Discount { id: string; name: string; kind: DiscountKind; value: number; applies: 'order' | 'item'; active: boolean; sort: number }
export type DiscountDraft = Omit<Discount, 'id' | 'sort'> & { id: string | null }
export interface VoucherRow {
  id: string; name: string; kind: DiscountKind; value: number; max_uses: number | null; uses: number
  valid_until: string; active: boolean; code_last4: string
}
export type VoucherDraft = Omit<VoucherRow, 'id' | 'uses' | 'code_last4'> & { id: string | null }
export type VoucherCheck =
  | { ok: true; voucher_id: string; name: string; kind: DiscountKind; value: number }
  | { ok: false; reason: 'unknown' | 'expired' | 'used_up' | 'off' }
export interface SaleDiscount { n: number; line_no: number | null; source: 'preset' | 'custom' | 'voucher'; name: string; amount_ore: number }
export interface SaleLine {
  line_no: number; parent_line_no: number | null; line_type: 'item' | 'meal' | 'choice' | 'extra' | 'giftcard' | 'remove'
  slot_name: string | null; name: string; qty: number; unit_price_ore: number; line_total_ore: number
  /** This top-level line's share of the order's discounts (0 or missing = none). */
  discount_ore?: number
}
export interface Payment {
  method: 'cash' | 'card' | 'giftcard' | 'online'; amount_ore: number; tendered_ore: number | null; change_ore: number | null; external_ref: string | null
  /** Gift card payments only: the card's last 4 letters and what is on it now. */
  last4?: string; balance_ore?: number
}
export type GiftReason = 'unknown' | 'not_paid' | 'expired' | 'off' | 'empty' | 'already_used'
export type GiftCheck =
  | { ok: true; card_id: string; last4: string; balance_ore: number; valid_until: string }
  | { ok: false; reason: GiftReason }
export type GiftPayResult =
  | { ok: true; card_id: string; last4: string; used_ore: number; balance_ore: number; still_to_pay_ore: number; paid: boolean }
  | { ok: false; reason: GiftReason }
export interface GiftCardCode { card_id: string; code: string; value_ore: number; valid_until: string }
export interface GiftCardMove { kind: 'issue' | 'redeem' | 'refund' | 'cancel' | 'void' | 'extend'; amount_ore: number; sale_id: string | null
  order_no: number | null; business_day: string | null; created_at: string }
export interface GiftCardInfo {
  card_id: string; last4: string; value_ore: number; balance_ore: number; valid_until: string; active: boolean
  problem: 'not_paid' | 'expired' | 'off' | 'empty' | null; moves: GiftCardMove[]
}
export interface SaleRecord {
  id: string; order_no: number; business_day: string; dine: 'eat_in' | 'takeaway'; status: string
  kind: 'sale' | 'refund'; refers_to: string | null
  total_ore: number; vat_rate: number; vat_ore: number; created_at: string; finished_at: string | null; staff_id: string
  /** 'online' for an order paid in the app (no staff member; the customer's name and a pickup time instead). */
  channel?: 'till' | 'online'; customer_name?: string | null; pickup_at?: string | null
  lines: SaleLine[]; payments: Payment[]; discounts: SaleDiscount[]
  /** Gift cards sold in this order (only the last 4 letters; the code itself comes from giftCardCodesForSale). */
  sold_cards?: { id: string; code_last4: string; sold_line_no: number; value_ore: number; valid_until: string; used: boolean }[]
}

export interface CardStatus { key_set: boolean; merchant_set: boolean; reader_id: string | null; reader_name: string | null }
export type CardState = 'pending' | 'successful' | 'failed' | 'cancelled'
export interface CardStarted { attempt_id: string; status: CardState; message: string }
export interface CardChecked { status: CardState; sale_id: string; transaction_code?: string | null; mismatch?: boolean }
export interface OpenCardAttempt { id: string; sale_id: string; amount_ore: number; created_at: string; order_no: number }

export interface HistoryFilters { staff_id?: string; method?: 'cash' | 'card' | 'giftcard' | 'online'; dine?: 'eat_in' | 'takeaway'; channel?: 'till' | 'online'; kind?: 'sale' | 'refund'; order_no?: number }
export interface HistoryRow {
  id: string; business_day: string; order_no: number; finished_at: string | null; kind: 'sale' | 'refund'; refers_to: string | null
  original_order_no: number | null; original_business_day: string | null; staff_name: string | null; summary: string | null
  total_ore: number; net_ex_vat_ore: number; cost_ore: number; profit_ore: number; missing: number
  channel?: 'till' | 'online'; customer_name?: string | null
}
export interface HistoryResult {
  totals: { orders: number; net_ex_vat_ore: number; cost_ore: number; profit_ore: number; missing_lines: number }
  rows: HistoryRow[]; has_more: boolean
}
export interface OrderRow {
  id: string; order_no: number; business_day: string; kind: 'sale' | 'refund'; refers_to: string | null
  dine: 'eat_in' | 'takeaway'; status: 'pending' | 'paid' | 'cancelled'; total_ore: number; created_at: string; finished_at: string | null
  methods: ('cash' | 'card' | 'giftcard' | 'online')[]
  channel?: 'till' | 'online'; customer_name?: string | null; pickup_at?: string | null
}
export interface RefundInfo {
  sale_id: string; original_sale_id: string; reason: string; approved_by: string
  lines: { line_no: number; qty: number; discount_ore?: number }[]; created_at: string
}
export type RefundResult =
  | { ok: true; refund_id: string; order_no: number; total_ore: number
      back?: ({ card_id: string; last4: string; amount_ore: number } | { method: 'cash' | 'card'; amount_ore: number })[] }
  | { ok: false; reason: 'invalid' | 'locked' | 'not_manager' }

// ---------- End of day ----------
export interface PeriodReport {
  seq: { from: number; to: number }
  sales: { count: number; total_ore: number; vat_ore: number }
  refunds: { count: number; total_ore: number; vat_ore: number }
  net_ore: number
  vat: { rate: number; sales_vat_ore: number; refund_vat_ore: number; net_vat_ore: number; net_ex_vat_ore: number }[]
  methods: { cash_in_ore: number; cash_out_ore: number; card_in_ore: number; card_out_ore: number; giftcard_in_ore?: number; giftcard_out_ore?: number
    online_in_ore?: number; online_out_ore?: number }
  dine: { eat_in_ore: number; takeaway_ore: number }
  staff: { staff_id: string; name: string; sales_count: number; sales_ore: number; refunds_count: number; refunds_ore: number }[]
  items: { name: string; line_type: 'item' | 'meal' | 'choice' | 'extra'; qty: number; amount_ore: number }[]
  /** Missing on Z reports made before gift cards existed. Sales/refunds/net above are food only. */
  gift_cards?: { sold_count: number; sold_ore: number; refunded_count: number; refunded_ore: number; redeemed_ore: number; returned_ore: number }
  /** All money taken, gift cards included (missing on older reports). */
  taken?: { sales_ore: number; refunds_ore: number }
  cancelled: { count: number; total_ore: number }
  /** Missing on Z reports made before discounts existed. */
  discounts?: {
    count: number; amount_ore: number; refunded_ore: number
    by_name: { name: string; source: 'preset' | 'custom' | 'voucher'; count: number; amount_ore: number }[]
    by_staff: { staff_id: string; name: string; count: number; amount_ore: number }[]
  }
  first: { business_day: string; order_no: number } | null
  last: { business_day: string; order_no: number } | null
}
export interface PendingOrder { sale_id: string; order_no: number; business_day: string; total_ore: number; card_pending: boolean }
export interface XReport {
  report: PeriodReport; pending: PendingOrder[]; last_z_no: number | null
  period_start: string | null; opening_ore: number | null; expected_ore: number | null
}
export interface ZReport {
  id: string; z_no: number; from_seq: number; to_seq: number; period_start: string; period_end: string
  closed_by: string; approved_by: string; opening_ore: number; expected_ore: number; counted_ore: number
  difference_ore: number; reason: string | null; to_bank_ore: number; next_opening_ore: number
  grand_sales_ore: number; grand_refunds_ore: number; report: PeriodReport; created_at: string; hash: string
}
export type ZListRow = Pick<ZReport, 'id' | 'z_no' | 'period_start' | 'period_end' | 'counted_ore' | 'difference_ore'> & { net_ore: number }
export interface CloseInput { counted_ore: number; to_bank_ore: number; reason: string; manager_id: string; manager_pin: string; starting_ore: number | null }
export type CloseResult =
  | { ok: true; z_id: string; z_no: number }
  | { ok: false; reason: 'invalid' | 'locked' | 'not_manager' }

export type KitchenStatus = 'new' | 'done' | 'collected'
export type KitchenLine = Pick<SaleLine, 'line_no' | 'parent_line_no' | 'line_type' | 'slot_name' | 'name' | 'qty'> & { item_id?: string | null }
/** An ingredient and how much of it went into today's orders (refunds and leave-outs taken off). */
export interface UsedIngredient { ingredient_id: string; name: string; unit: 'g' | 'ml' | 'pcs'; qty: number }
/** What online customers get right now. A pause that ran out, or yesterday's close, already reads as open. */
export interface OnlineStatus {
  state: 'open' | 'delayed' | 'paused' | 'closed'
  delay_min: number
  /** When a pause ends (only while paused). */
  reopens_at: string | null
  /** The earliest pickup an online customer can choose (only while open or delayed). */
  earliest_pickup: string | null
  /** Most online orders per 15-minute pickup slot. */
  slot_max: number
}
export type OnlineAction = 'open' | 'delay' | 'pause' | 'close_today'
export const ONLINE_OPEN: OnlineStatus = { state: 'open', delay_min: 0, reopens_at: null, earliest_pickup: null, slot_max: 3 }
export interface KitchenToday {
  business_day: string; items: { item_id: string; qty: number }[]
  /** Minutes after payment when an order in New turns red. */
  target_min: number
  used: UsedIngredient[]
  online: OnlineStatus
}
export interface KitchenTicket {
  sale_id: string; status: KitchenStatus; updated_at: string
  order_no: number; dine: 'eat_in' | 'takeaway'; paid_at: string; lines: KitchenLine[]
  /** 'online' for an order paid in the app; then it has the customer's name and a pickup time. */
  channel: 'till' | 'online'; customer_name: string | null; pickup_at: string | null
}

export class SessionExpired extends Error {
  constructor() { super('Your sign-in has expired. Please type your code again.') }
}

import { backOfficeError, codeResultMessage } from './logic'

export type LookWhich = 'lock' | 'menu'
const lookUrls = new Map<string, { url: string; until: number }>()

function plain(error: { message?: string; code?: string } | null): Error {
  const msg = error?.message ?? 'Something went wrong.'
  if (/Invalid login credentials/i.test(msg)) return new Error('Email or password is not right.')
  if (/Email not confirmed/i.test(msg)) return new Error('This email is not confirmed yet. Check your inbox, or confirm it in Supabase.')
  if (/fetch|network/i.test(msg)) return new Error('Cannot reach the internet or Supabase. Check your connection.')
  if (msg === 'not allowed') return new Error(backOfficeError(msg))
  if (/PIN sign-in has expired/.test(msg)) return new SessionExpired()
  return new Error(msg.charAt(0).toUpperCase() + msg.slice(1))
}

/** How an order is read: on the till with the person's sign-in (token), or in the back office for the shop (no token). */
export type OrderVia = { storeId: string; token?: string }
interface OrderDetail {
  sale: Omit<SaleRecord, 'lines' | 'payments' | 'discounts' | 'sold_cards'> & { store_id?: string }
  lines: SaleLine[]; payments: Payment[]; discounts: SaleDiscount[]; refunds: RefundInfo[]
  gift_cards: { id: string; code_last4: string; balance_ore: number }[]
  sold_cards: NonNullable<SaleRecord['sold_cards']>
  gift_returned: { card_id: string; amount_ore: number }[]
}

export function makeApi(db: SupabaseClient) {
  async function orderDetail(saleId: string, via: OrderVia): Promise<OrderDetail> {
    const { data, error } = await db.rpc('order_detail', via.token
      ? { p_store: via.storeId, p_sale: saleId, p_token: via.token } : { p_store: via.storeId, p_sale: saleId })
    if (error) throw plain(error)
    return data as OrderDetail
  }
  return {
    async signIn(email: string, password: string) {
      const { error } = await db.auth.signInWithPassword({ email: email.trim(), password })
      if (error) throw plain(error)
    },
    async signOut() {
      await db.auth.signOut()
    },
    async currentUserEmail(): Promise<string | null> {
      const { data } = await db.auth.getSession()
      return data.session?.user.email ?? null
    },
    async getMembership(): Promise<Membership | null> {
      const { data: u } = await db.auth.getUser()
      if (!u.user) return null
      const { data, error } = await db
        .from('store_members')
        .select('store_id, role, stores(name)')
        .eq('user_id', u.user.id)
        .limit(1)
      if (error) throw plain(error)
      const row = data?.[0] as any
      if (!row) return null
      const store = Array.isArray(row.stores) ? row.stores[0] : row.stores
      return { store_id: row.store_id, role: row.role, store_name: store?.name ?? 'My store' }
    },
    async createStore(name: string): Promise<string> {
      const { data, error } = await db.rpc('bootstrap_store', { p_name: name.trim() })
      if (error) throw plain(error)
      return data as string
    },
    async listStaff(storeId: string): Promise<Staff[]> {
      const { data, error } = await db
        .from('staff')
        .select(STAFF_COLUMNS)
        .eq('store_id', storeId)
        .order('display_name')
      if (error) throw plain(error)
      return (data ?? []) as Staff[]
    },
    async listRoles(storeId: string): Promise<Role[]> {
      const { data, error } = await db.from('roles').select('id, name, kind, perms, sort').eq('store_id', storeId).order('sort')
      if (error) throw plain(error)
      return (data ?? []) as Role[]
    },
    async saveRole(storeId: string, r: { id: string | null; name: string; perms: string[] }): Promise<string> {
      const { data, error } = await db.rpc('save_role', { p_store: storeId, p_id: r.id, p_name: r.name.trim(), p_perms: r.perms })
      if (error) throw plain(error)
      return data as string
    },
    async deleteRole(storeId: string, id: string): Promise<void> {
      const { error } = await db.rpc('delete_role', { p_store: storeId, p_id: id })
      if (error) throw plain(error)
    },
    async verifyPin(staffId: string, pin: string): Promise<PinResult> {
      const { data, error } = await db.rpc('verify_pin', { p_staff: staffId, p_pin: pin })
      if (error) throw plain(error)
      const row = (Array.isArray(data) ? data[0] : data) as PinResult | undefined
      return row ?? { ok: false, member_id: null, member_name: null, member_role: null, reason: 'invalid' }
    },
    async saveStaff(args: ReturnType<typeof import('./logic').staffPayload>): Promise<string> {
      const { data, error } = await db.rpc('upsert_staff', args)
      if (error) throw plain(error)
      if (!data) throw new Error('That code is already taken.')  // nothing was saved
      return data as string
    },
    async getMenu(storeId: string): Promise<Menu> {
      const results = await Promise.all(MENU_TABLES.map(([, table, cols]) =>
        db.from(table).select(cols).eq('store_id', storeId).order('sort')))
      const menu = {} as Menu
      results.forEach(({ data, error }, i) => {
        if (error) throw plain(error)
        ;(menu as any)[MENU_TABLES[i][0]] = data ?? []
      })
      return menu
    },
    async saveCategory(storeId: string, c: { id: string | null; name: string; sort: number; active: boolean; colour?: string | null }): Promise<string> {
      const { data, error } = await db.rpc('save_category', { p_store: storeId, p_id: c.id, p_name: c.name.trim(), p_sort: c.sort, p_active: c.active })
      if (error) throw plain(error)
      if (c.colour !== undefined) {
        const r = await db.rpc('set_category_colour', { p_store: storeId, p_category: data as string, p_colour: c.colour })
        if (r.error) throw plain(r.error)
      }
      return data as string
    },
    async saveExtrasGroup(storeId: string, g: { id: string | null; name: string; max_select: number | null; active: boolean; extras: ExtraDraft[] }): Promise<string> {
      const { data, error } = await db.rpc('save_modifier_group', {
        p_store: storeId, p_id: g.id, p_name: g.name.trim(), p_max_select: g.max_select, p_active: g.active,
        p_modifiers: g.extras.map((e) => ({ id: e.id, name: e.name.trim(), price_ore: e.price_ore, active: e.active })),
      })
      if (error) throw plain(error)
      return data as string
    },
    async saveItem(storeId: string, d: ItemDraft): Promise<string> {
      const { data, error } = await db.rpc('save_item', {
        p_store: storeId, p_id: d.id, p_category: d.category_id, p_name: d.name.trim(), p_kind: d.kind,
        p_price_ore: d.price_ore, p_active: d.active, p_sort: d.sort, p_groups: d.group_ids,
        p_slots: d.kind === 'meal' ? d.slots.map((s) => ({ name: s.name.trim(), options: s.options })) : null,
      })
      if (error) throw plain(error)
      if (d.recipe !== undefined) {
        const r = await db.rpc('set_item_recipe', { p_store: storeId, p_item: data as string, p_lines: d.recipe })
        if (r.error) throw plain(r.error)
      }
      if (d.ingredients !== undefined && !d.recipe?.length) {
        const r = await db.rpc('set_item_ingredients', { p_store: storeId, p_item: data as string, p_text: d.ingredients.trim() })
        if (r.error) throw plain(r.error)
      }
      if (d.colour !== undefined) {
        const r = await db.rpc('set_item_colour', { p_store: storeId, p_item: data as string, p_colour: d.colour })
        if (r.error) throw plain(r.error)
      }
      return data as string
    },
    // ---------------- Ingredients and food cost (back office only) ----------------
    async listIngredients(storeId: string): Promise<Ingredient[]> {
      const { data, error } = await db.from('ingredients').select('id, name, unit, pack_qty, pack_price_ore, active')
        .eq('store_id', storeId).order('name')
      if (error) throw plain(error)
      return ((data ?? []) as any[]).map((i) => ({ ...i, pack_qty: Number(i.pack_qty) })) as Ingredient[]
    },
    async saveIngredient(storeId: string, i: Omit<Ingredient, 'id'> & { id: string | null }): Promise<string> {
      const { data, error } = await db.rpc('save_ingredient', { p_store: storeId, p_id: i.id, p_name: i.name.trim(), p_unit: i.unit,
        p_pack_qty: i.pack_qty, p_pack_price_ore: i.pack_price_ore, p_active: i.active })
      if (error) throw plain(error)
      return data as string
    },
    async deleteIngredient(storeId: string, id: string) {
      const { error } = await db.rpc('delete_ingredient', { p_store: storeId, p_id: id })
      if (error) throw plain(error)
    },
    async listRecipes(storeId: string): Promise<{ items: Record<string, RecipeLine[]>; modifiers: Record<string, RecipeLine[]> }> {
      const [a, b] = await Promise.all([
        db.from('item_ingredients').select('item_id, ingredient_id, qty, sort').eq('store_id', storeId).order('sort'),
        db.from('modifier_ingredients').select('modifier_id, ingredient_id, qty, sort').eq('store_id', storeId).order('sort'),
      ])
      if (a.error) throw plain(a.error)
      if (b.error) throw plain(b.error)
      const group = (rows: any[], key: string) => rows.reduce<Record<string, RecipeLine[]>>((m, r) => {
        (m[r[key]] ??= []).push({ ingredient_id: r.ingredient_id, qty: Number(r.qty) }); return m
      }, {})
      return { items: group(a.data ?? [], 'item_id'), modifiers: group(b.data ?? [], 'modifier_id') }
    },
    async setItemRecipe(storeId: string, itemId: string, lines: RecipeLine[]) {
      const { error } = await db.rpc('set_item_recipe', { p_store: storeId, p_item: itemId, p_lines: lines })
      if (error) throw plain(error)
    },
    async setModifierRecipe(storeId: string, modifierId: string, lines: RecipeLine[]) {
      const { error } = await db.rpc('set_modifier_recipe', { p_store: storeId, p_modifier: modifierId, p_lines: lines })
      if (error) throw plain(error)
    },
    async costReport(storeId: string, from: string, to: string): Promise<CostReport> {
      const { data, error } = await db.rpc('cost_report', { p_store: storeId, p_from: from, p_to: to })
      if (error) throw plain(error)
      return data as CostReport
    },
    async setItemActive(storeId: string, itemId: string, active: boolean) {
      const { error } = await db.rpc('set_item_active', { p_store: storeId, p_item: itemId, p_active: active })
      if (error) throw plain(error)
    },
    async startStaffSession(staffId: string, pin: string): Promise<StaffSession> {
      const { data, error } = await db.rpc('start_staff_session', { p_staff: staffId, p_pin: pin })
      if (error) throw plain(error)
      const row = (Array.isArray(data) ? data[0] : data) as StaffSession | undefined
      return row ?? { ok: false, token: null, member_id: null, member_name: null, member_role: null, reason: 'invalid', member_perms: null }
    },
    async startSessionByCode(storeId: string, code: string): Promise<StaffSession> {
      const { data, error } = await db.rpc('start_staff_session_by_code', { p_store: storeId, p_code: code })
      if (error) throw plain(error)
      const row = (Array.isArray(data) ? data[0] : data) as StaffSession | undefined
      return row ?? { ok: false, token: null, member_id: null, member_name: null, member_role: null, reason: 'invalid', member_perms: null }
    },
    async staffWithoutCode(storeId: string): Promise<{ id: string; display_name: string }[]> {
      const { data, error } = await db.rpc('staff_without_code', { p_store: storeId })
      if (error) throw plain(error)
      return (data ?? []) as { id: string; display_name: string }[]
    },
    async setOwnCode(token: string, code: string) {
      const { data, error } = await db.rpc('set_own_code', { p_token: token, p_code: code })
      if (error) throw plain(error)
      if (data === 'taken') throw new Error('That code is already taken.')
      if (data === 'paused') throw new Error(codeResultMessage('paused'))
    },
    async openBackOffice(token: string) {
      const { error } = await db.rpc('open_back_office', { p_token: token })
      if (error) throw plain(error)
    },
    async closeBackOffice(storeId: string) {
      const { error } = await db.rpc('close_back_office', { p_store: storeId })
      if (error) throw plain(error)
    },
    async endStaffSession(token: string) {
      await db.rpc('end_staff_session', { p_token: token })
    },
    async getSettings(storeId: string): Promise<StoreSettings> {
      const { data, error } = await db.from('settings')
        .select('tax_rate, currency, receipt_header, receipt_footer, address, cvr, phone, business_day_close, timezone, online_slot_max, lock_bg_path, lock_bg_tiny, menu_bg_path, menu_bg_tiny')
        .eq('store_id', storeId).limit(1)
      if (error) throw plain(error)
      const row = (data?.[0] ?? {}) as any
      return {
        tax_rate: Number(row.tax_rate ?? 0), currency: row.currency ?? null, receipt_header: row.receipt_header ?? null,
        receipt_footer: row.receipt_footer ?? null, address: row.address ?? null, cvr: row.cvr ?? null, phone: row.phone ?? null,
        business_day_close: String(row.business_day_close ?? '04:00').slice(0, 5), timezone: row.timezone ?? null,
        online_slot_max: Number(row.online_slot_max ?? 3),
        lock_bg_path: row.lock_bg_path ?? null, lock_bg_tiny: row.lock_bg_tiny ?? null,
        menu_bg_path: row.menu_bg_path ?? null, menu_bg_tiny: row.menu_bg_tiny ?? null,
      }
    },
    /** Owner only (checked by the database). */
    async saveSettings(storeId: string, d: SettingsDraft) {
      const { error } = await db.rpc('save_settings', {
        p_store: storeId, p_name: d.name, p_address: d.address, p_cvr: d.cvr, p_phone: d.phone, p_header: d.header,
        p_footer: d.footer, p_tax_rate: d.tax_rate, p_day_close: d.day_close,
      })
      if (error) throw plain(error)
    },
    // ---------- End of day: figures always come from the database ----------
    async xReport(token: string): Promise<XReport> {
      const { data, error } = await db.rpc('x_report', { p_token: token })
      if (error) throw plain(error)
      return data as XReport
    },
    async closeDay(token: string, c: CloseInput): Promise<CloseResult> {
      const { data, error } = await db.rpc('close_day', {
        p_token: token, p_counted_ore: c.counted_ore, p_to_bank_ore: c.to_bank_ore, p_reason: c.reason.trim(),
        p_manager: c.manager_id, p_manager_pin: c.manager_pin, p_starting_ore: c.starting_ore,
      })
      if (error) throw plain(error)
      return data as CloseResult
    },
    async listZ(storeId: string): Promise<ZListRow[]> {
      const { data, error } = await db.from('z_reports')
        .select('id, z_no, period_start, period_end, counted_ore, difference_ore, net_ore:report->net_ore')
        .eq('store_id', storeId).order('z_no', { ascending: false })
      if (error) throw plain(error)
      return ((data ?? []) as any[]).map((r) => ({ ...r, net_ore: Number(r.net_ore ?? 0) }))
    },
    async getZ(zId: string): Promise<ZReport> {
      const { data, error } = await db.from('z_reports')
        .select('id, z_no, from_seq, to_seq, period_start, period_end, closed_by, approved_by, opening_ore, expected_ore, counted_ore, difference_ore, reason, to_bank_ore, next_opening_ore, grand_sales_ore, grand_refunds_ore, report, created_at, hash')
        .eq('id', zId).limit(1)
      if (error) throw plain(error)
      const z = (data as any[])?.[0]
      if (!z) throw new Error('Z report not found.')
      return { ...z, grand_sales_ore: Number(z.grand_sales_ore), grand_refunds_ore: Number(z.grand_refunds_ore) }
    },
    /** The Z report just closed at the till: only for the person who closed it or the manager who approved it, for 1 hour. */
    async getTillZ(token: string, zId: string): Promise<ZReport> {
      const { data, error } = await db.rpc('till_z_report', { p_token: token, p_z: zId })
      if (error) throw plain(error)
      const z = data as any
      return { ...z, grand_sales_ore: Number(z.grand_sales_ore), grand_refunds_ore: Number(z.grand_refunds_ore) }
    },
    async zReprinted(zId: string) {
      const { error } = await db.rpc('z_reprinted', { p_z: zId })
      if (error) throw plain(error)
    },
    async createSale(token: string, dine: 'eat_in' | 'takeaway', lines: unknown[], discounts: unknown[] = []): Promise<CreatedSale> {
      const { data, error } = await db.rpc('create_sale', { p_token: token, p_dine: dine, p_lines: lines, p_discounts: discounts })
      if (error) throw plain(error)
      return data as CreatedSale
    },
    async payCash(token: string, saleId: string, tenderedOre: number): Promise<{ change_ore: number }> {
      const { data, error } = await db.rpc('pay_cash', { p_token: token, p_sale: saleId, p_tendered_ore: tenderedOre })
      if (error) throw plain(error)
      return data as { change_ore: number }
    },
    async cancelSale(token: string, saleId: string) {
      const { error } = await db.rpc('cancel_sale', { p_token: token, p_sale: saleId })
      if (error) throw plain(error)
    },
    async getSale(saleId: string, via: OrderVia): Promise<SaleRecord> {
      const d = await orderDetail(saleId, via)
      const cards = new Map(d.gift_cards.map((c) => [c.id, c]))
      const payments = d.payments.map((x) => {
        const c = x.method === 'giftcard' ? cards.get(x.external_ref ?? '') : undefined
        return c ? { ...x, last4: c.code_last4, balance_ore: c.balance_ore } : x
      })
      return { ...d.sale, vat_rate: Number(d.sale.vat_rate), lines: d.lines, payments, discounts: d.discounts,
        sold_cards: d.sold_cards.length ? d.sold_cards : undefined }
    },
    // ---------- Gift cards. Codes are sent as typed: the database reads them (and never stores them in the clear). ----------
    async payGiftCard(token: string, saleId: string, code: string): Promise<GiftPayResult> {
      const { data, error } = await db.rpc('pay_giftcard', { p_token: token, p_sale: saleId, p_code: code.trim() })
      if (error) throw plain(error)
      return data as GiftPayResult
    },
    async checkGiftCard(token: string, code: string): Promise<GiftCheck> {
      const { data, error } = await db.rpc('check_gift_card', { p_token: token, p_code: code.trim() })
      if (error) throw plain(error)
      return data as GiftCheck
    },
    /** The codes of the gift cards sold in a paid order: only shown for 15 minutes after payment. */
    async giftCardCodesForSale(token: string, saleId: string): Promise<GiftCardCode[]> {
      const { data, error } = await db.rpc('gift_card_codes_for_sale', { p_token: token, p_sale: saleId })
      if (error) throw plain(error)
      return (data ?? []) as GiftCardCode[]
    },
    async findGiftCard(storeId: string, code: string): Promise<GiftCardInfo | null> {
      const { data, error } = await db.rpc('find_gift_card_admin', { p_store: storeId, p_code: code.trim() })
      if (error) throw plain(error)
      return (data ?? null) as GiftCardInfo | null
    },
    async setGiftCard(storeId: string, cardId: string, active: boolean, validUntil: string) {
      const { error } = await db.rpc('set_gift_card', { p_store: storeId, p_card: cardId, p_active: active, p_valid_until: validUntil })
      if (error) throw plain(error)
    },
    // ---------- Discounts and vouchers ----------
    async listDiscounts(storeId: string): Promise<Discount[]> {
      const { data, error } = await db.from('discounts').select('id, name, kind, value, applies, active, sort')
        .eq('store_id', storeId).order('name')
      if (error) throw plain(error)
      return (data ?? []) as Discount[]
    },
    async saveDiscount(storeId: string, d: DiscountDraft): Promise<string> {
      const { data, error } = await db.rpc('save_discount', { p_store: storeId, p_id: d.id, p_name: d.name.trim(), p_kind: d.kind,
        p_value: d.value, p_applies: d.applies, p_active: d.active })
      if (error) throw plain(error)
      return data as string
    },
    /** A new voucher's code comes back once, here; later only voucherCode shows it. */
    async saveVoucher(storeId: string, v: VoucherDraft): Promise<{ id: string; code: string | null }> {
      const { data, error } = await db.rpc('save_voucher', { p_store: storeId, p_id: v.id, p_name: v.name.trim(), p_kind: v.kind,
        p_value: v.value, p_max_uses: v.max_uses, p_valid_until: v.valid_until, p_active: v.active })
      if (error) throw plain(error)
      return data as { id: string; code: string | null }
    },
    async voucherCode(storeId: string, voucherId: string): Promise<string> {
      const { data, error } = await db.rpc('voucher_code', { p_store: storeId, p_voucher: voucherId })
      if (error) throw plain(error)
      return data as string
    },
    async listVouchers(storeId: string): Promise<VoucherRow[]> {
      const { data, error } = await db.rpc('list_vouchers', { p_store: storeId })
      if (error) throw plain(error)
      return (data ?? []) as VoucherRow[]
    },
    async checkVoucher(token: string, code: string): Promise<VoucherCheck> {
      const { data, error } = await db.rpc('check_voucher', { p_token: token, p_code: code.trim() })
      if (error) throw plain(error)
      return data as VoucherCheck
    },
    // ---------- Orders and refunds ----------
    /** All orders and refunds of one business day (YYYY-MM-DD), newest first. */
    async listOrders(_storeId: string, day: string, token: string): Promise<OrderRow[]> {
      const { data, error } = await db.rpc('till_orders', { p_token: token, p_day: day })
      if (error) throw plain(error)
      return (data ?? []) as OrderRow[]
    },
    /** Back office history: one page of 50 (page null = everything, for the download). */
    async orderHistory(storeId: string, from: string, to: string, filters: HistoryFilters, page: number | null): Promise<HistoryResult> {
      const { data, error } = await db.rpc('order_history', { p_store: storeId, p_from: from, p_to: to, p_filters: filters, p_page: page })
      if (error) throw plain(error)
      return data as HistoryResult
    },
    /** Food cost of each line of one order (line no. → øre, null = not recorded). */
    async orderCosts(storeId: string, saleId: string): Promise<Map<number, number | null>> {
      const { data, error } = await db.rpc('order_costs', { p_store: storeId, p_sale: saleId })
      if (error) throw plain(error)
      return new Map(((data ?? []) as { line_no: number; cost_ore: number | null }[]).map((l) => [l.line_no, l.cost_ore]))
    },
    /** Refund details: either the refunds made against an order, or the details of one refund. */
    async getRefunds(by: { original: string } | { refund: string }, via: OrderVia): Promise<RefundInfo[]> {
      const d = await orderDetail('original' in by ? by.original : by.refund, via)
      return 'original' in by ? d.refunds.filter((r) => r.original_sale_id === by.original) : d.refunds.filter((r) => r.sale_id === by.refund)
    },
    /** What earlier refunds of an order already put back on each gift card (card id → øre). */
    async giftReturned(saleId: string, via: OrderVia): Promise<Map<string, number>> {
      const d = await orderDetail(saleId, via)
      return new Map(d.gift_returned.map((g) => [g.card_id, g.amount_ore]))
    },
    async createRefund(token: string, saleId: string, lines: { line_no: number; qty: number }[], reason: string,
                       method: 'cash' | 'card', managerId: string | null, managerPin: string | null): Promise<RefundResult> {
      const { data, error } = await db.rpc('create_refund', {
        p_token: token, p_sale: saleId, p_lines: lines, p_reason: reason.trim(), p_method: method, p_manager: managerId, p_manager_pin: managerPin,
      })
      if (error) throw plain(error)
      return data as RefundResult
    },
    // ---------- Card payments (SumUp). The SumUp key never comes near the app: the database talks to SumUp. ----------
    async cardStatus(storeId: string): Promise<CardStatus> {
      const { data, error } = await db.rpc('card_status', { p_store: storeId })
      if (error) throw plain(error)
      return data as CardStatus
    },
    async pairReader(storeId: string, code: string, name: string): Promise<string> {
      const { data, error } = await db.rpc('card_pair_reader', { p_store: storeId, p_code: code.trim(), p_name: name.trim() })
      if (error) throw plain(error)
      return data as string
    },
    async removeReader(storeId: string, readerId: string) {
      const { error } = await db.rpc('card_remove_reader', { p_store: storeId, p_reader: readerId })
      if (error) throw plain(error)
    },
    async cardStart(token: string, saleId: string): Promise<CardStarted> {
      const { data, error } = await db.rpc('card_start', { p_token: token, p_sale: saleId })
      if (error) throw plain(error)
      return data as CardStarted
    },
    async cardCheck(token: string, attemptId: string): Promise<CardChecked> {
      const { data, error } = await db.rpc('card_check', { p_token: token, p_attempt: attemptId })
      if (error) throw plain(error)
      return data as CardChecked
    },
    async cardCancel(token: string, attemptId: string) {
      const { error } = await db.rpc('card_cancel', { p_token: token, p_attempt: attemptId })
      if (error) throw plain(error)
    },
    /** Card payments that were started but whose result the till never saw (for example the till was closed). */
    async openCardAttempts(storeId: string): Promise<OpenCardAttempt[]> {
      const { data, error } = await db.rpc('open_card_attempts', { p_store: storeId })
      if (error) throw plain(error)
      return (data ?? []) as OpenCardAttempt[]
    },
    // ---------- Kitchen ----------
    /** Orders still in the kitchen ("new") or waiting at the counter ("done"), paid since `sinceIso`, oldest first. */
    async getKitchenTickets(token: string, sinceIso: string): Promise<KitchenTicket[]> {
      const { data, error } = await db.rpc('kitchen_orders', { p_token: token, p_since: sinceIso })
      if (error) throw plain(error)
      return ((data ?? []) as Partial<KitchenTicket>[]).map((t) =>
        ({ ...t, channel: t.channel ?? 'till', customer_name: t.customer_name ?? null, pickup_at: t.pickup_at ?? null }) as KitchenTicket)
    },
    /** How many of each menu item were sold this business day (refunds taken off). Managers only. */
    async kitchenToday(token: string): Promise<KitchenToday> {
      const { data, error } = await db.rpc('kitchen_today', { p_token: token })
      if (error) throw plain(error)
      const d = data as Partial<KitchenToday> & Pick<KitchenToday, 'business_day' | 'items'>
      return { business_day: d.business_day, items: d.items, target_min: d.target_min ?? 10,
        used: (d.used ?? []).map((u) => ({ ...u, qty: Number(u.qty) })), online: d.online ?? { ...ONLINE_OPEN } }
    },
    /** Open, delay (15/30/45 min), pause (15/30/60 min) or close online orders for today. Needs the Online orders tick; logged. */
    async setOnlineStatus(token: string, action: OnlineAction, minutes?: number): Promise<OnlineStatus> {
      const { data, error } = await db.rpc('set_online_status', { p_token: token, p_action: action, p_minutes: minutes ?? null })
      if (error) throw plain(error)
      return data as OnlineStatus
    },
    /** The most online orders per 15-minute pickup slot (1–20). Owner only. */
    // ---------- Own pictures (lock screen, menu background) ----------
    /** Uploads a shrunk JPEG into the shop's folder; returns where it is stored. */
    async uploadLook(storeId: string, which: LookWhich, jpeg: Blob): Promise<string> {
      const path = `${storeId}/${which}-${crypto.randomUUID()}.jpg`
      const { error } = await db.storage.from('looks').upload(path, jpeg, { contentType: 'image/jpeg', upsert: false, cacheControl: '86400' })
      if (error) throw plain(error)
      return path
    },
    /** Owner only (checked by the database): use this picture (or, with nulls, none). */
    async setLook(storeId: string, which: LookWhich, path: string | null, tiny: string | null): Promise<void> {
      const { error } = await db.rpc('set_look', { p_store: storeId, p_which: which, p_path: path, p_tiny: tiny })
      if (error) throw plain(error)
    },
    async removeLookFile(path: string): Promise<void> {
      lookUrls.delete(path)
      const { error } = await db.storage.from('looks').remove([path])
      if (error) throw plain(error)
    },
    /** A link to the picture, good for a day; kept for the session. */
    async lookUrl(path: string): Promise<string> {
      const hit = lookUrls.get(path)
      if (hit && hit.until > Date.now()) return hit.url
      const { data, error } = await db.storage.from('looks').createSignedUrl(path, 86400)
      if (error || !data) throw plain(error)
      lookUrls.set(path, { url: data.signedUrl, until: Date.now() + 23 * 3600 * 1000 })
      return data.signedUrl
    },
    async setOnlineSlotMax(storeId: string, max: number): Promise<number> {
      const { data, error } = await db.rpc('set_online_slot_max', { p_store: storeId, p_max: max })
      if (error) throw plain(error)
      return data as number
    },
    /** Changes the shop's prep target (1–120 minutes). Needs the Kitchen tick; logged. */
    async setKitchenTarget(token: string, minutes: number): Promise<number> {
      const { data, error } = await db.rpc('set_kitchen_target', { p_token: token, p_minutes: minutes })
      if (error) throw plain(error)
      return data as number
    },
    async setTicketStatus(token: string, saleId: string, status: KitchenStatus) {
      const { error } = await db.rpc('set_ticket_status', { p_token: token, p_sale: saleId, p_status: status })
      if (error) throw plain(error)
    },
    /** Calls `onChange` whenever a kitchen ticket of this store appears or changes, and `onLive(true/false)` as the
     *  live connection comes and goes. Returns a function that stops listening. */
    watchKitchen(storeId: string, onChange: () => void, onLive: (live: boolean) => void = () => {}): () => void {
      const channel = db
        .channel(`kitchen-${storeId}`)
        .on('postgres_changes', { event: '*', schema: 'public', table: 'kitchen_tickets', filter: `store_id=eq.${storeId}` }, () => onChange())
        .subscribe((status) => {
          onLive(status === 'SUBSCRIBED')
          if (status === 'SUBSCRIBED') onChange() // catch anything that happened while not connected
        })
      return () => { db.removeChannel(channel) }
    },
    async addMember(storeId: string, email: string, role: 'manager' | 'till') {
      const { error } = await db.rpc('add_member', { p_store: storeId, p_email: email.trim(), p_role: role })
      if (error) throw plain(error)
    },
  }
}

export type Api = ReturnType<typeof makeApi>

export function createApi(): Api {
  const { url, key } = readConfig(import.meta.env)
  return makeApi(createClient(url, key))
}
