import { describe, it, expect } from 'vitest'
import { readConfig } from '../src/config'

const jwt = (payload: object) =>
  'eyJhbGciOiJIUzI1NiJ9.' + btoa(JSON.stringify(payload)).replace(/=+$/, '') + '.sig'

describe('readConfig', () => {
  it('complains clearly when the key is missing', () => {
    expect(() => readConfig({})).toThrow(/publishable key/)
  })
  it('refuses a secret key', () => {
    expect(() => readConfig({ VITE_SUPABASE_PUBLISHABLE_KEY: 'sb_secret_abc' })).toThrow(/secret/)
  })
  it('refuses a service_role key', () => {
    expect(() => readConfig({ VITE_SUPABASE_PUBLISHABLE_KEY: jwt({ role: 'service_role' }) })).toThrow(/secret/)
  })
  it('accepts a publishable key', () => {
    const c = readConfig({ VITE_SUPABASE_PUBLISHABLE_KEY: 'sb_publishable_abc' })
    expect(c).toEqual({ url: 'https://dufebiwvpnubkzsmxtxn.supabase.co', key: 'sb_publishable_abc' })
  })
})
