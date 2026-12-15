// The ONLY file that talks to Supabase.
import { createClient, type SupabaseClient } from '@supabase/supabase-js'
import { readConfig } from './config'
import type { MemberRole } from './logic'

// Never add pin_hash here.
export const STAFF_COLUMNS = 'id, store_id, display_name, role, active'

export interface Staff {
  id: string
  store_id: string
  display_name: string
  role: 'cashier' | 'manager' | 'owner'
  active: boolean
}
export interface Membership { store_id: string; role: MemberRole; store_name: string }
export interface PinResult {
  ok: boolean
  member_id: string | null
  member_name: string | null
  member_role: string | null
  reason: string
}


// ---------- Menu ----------
export interface Category { id: string; name: string; sort: number; active: boolean }
export interface MenuItem { id: string; category_id: string; name: string; kind: 'item' | 'meal'; price_ore: number; sort: number; active: boolean }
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
}
export interface ExtraDraft { id: string | null; name: string; price_ore: number; active: boolean }

const MENU_TABLES: [keyof Menu, string, string][] = [
  ['categories', 'menu_categories', 'id, name, sort, active'],
  ['items', 'menu_items', 'id, category_id, name, kind, price_ore, sort, active'],
  ['groups', 'modifier_groups', 'id, name, max_select, sort, active'],
  ['extras', 'modifiers', 'id, group_id, name, price_ore, sort, active'],
  ['links', 'item_modifier_groups', 'item_id, group_id, sort'],
  ['slots', 'meal_slots', 'id, meal_item_id, name, sort'],
  ['options', 'meal_slot_options', 'slot_id, item_id, price_ore, sort'],
]

function plain(error: { message?: string; code?: string } | null): Error {
  const msg = error?.message ?? 'Something went wrong.'
  if (/Invalid login credentials/i.test(msg)) return new Error('Email or password is not right.')
  if (/Email not confirmed/i.test(msg)) return new Error('This email is not confirmed yet. Check your inbox, or confirm it in Supabase.')
  if (/fetch|network/i.test(msg)) return new Error('Cannot reach the internet or Supabase. Check your connection.')
  if (msg === 'not allowed') return new Error('Your account is not allowed to do that.')
  return new Error(msg.charAt(0).toUpperCase() + msg.slice(1))
}

export function makeApi(db: SupabaseClient) {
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
    async verifyPin(staffId: string, pin: string): Promise<PinResult> {
      const { data, error } = await db.rpc('verify_pin', { p_staff: staffId, p_pin: pin })
      if (error) throw plain(error)
      const row = (Array.isArray(data) ? data[0] : data) as PinResult | undefined
      return row ?? { ok: false, member_id: null, member_name: null, member_role: null, reason: 'invalid' }
    },
    async saveStaff(args: ReturnType<typeof import('./logic').staffPayload>): Promise<string> {
      const { data, error } = await db.rpc('upsert_staff', args)
      if (error) throw plain(error)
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
    async saveCategory(storeId: string, c: { id: string | null; name: string; sort: number; active: boolean }): Promise<string> {
      const { data, error } = await db.rpc('save_category', { p_store: storeId, p_id: c.id, p_name: c.name.trim(), p_sort: c.sort, p_active: c.active })
      if (error) throw plain(error)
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
      return data as string
    },
    async setItemActive(storeId: string, itemId: string, active: boolean) {
      const { error } = await db.rpc('set_item_active', { p_store: storeId, p_item: itemId, p_active: active })
      if (error) throw plain(error)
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
