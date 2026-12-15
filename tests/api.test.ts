import { describe, it, expect } from 'vitest'
import { makeApi, STAFF_COLUMNS } from '../src/api'

function fakeClient(log: string[]) {
  const q: any = {
    select(cols: string) { log.push('select:' + cols); return q },
    eq() { return q },
    order() { return Promise.resolve({ data: [], error: null }) },
  }
  return {
    from(t: string) { log.push('from:' + t); return q },
    rpc(fn: string, args: object) {
      log.push('rpc:' + fn)
      if (fn === 'verify_pin') return Promise.resolve({ data: [{ ok: false, reason: 'locked' }], error: null })
      return Promise.resolve({ data: null, error: { message: 'a store already exists; ask the owner to add you' } })
    },
    auth: {},
  } as any
}

describe('api', () => {
  it('reads staff with only the safe columns', async () => {
    const log: string[] = []
    await makeApi(fakeClient(log)).listStaff('store-1')
    expect(STAFF_COLUMNS).toBe('id, store_id, display_name, role, active')
    expect(log).toContain('select:' + STAFF_COLUMNS)
    expect(log.join()).not.toMatch(/pin_hash|\*/)
  })
  it('returns the first row from verify_pin', async () => {
    const r = await makeApi(fakeClient([])).verifyPin('a', '1234')
    expect(r.reason).toBe('locked')
  })
  it('turns server errors into plain messages', async () => {
    await expect(makeApi(fakeClient([])).createStore('Shop')).rejects.toThrow(/already exists/)
  })
})
