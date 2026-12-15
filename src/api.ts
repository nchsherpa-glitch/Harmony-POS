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
