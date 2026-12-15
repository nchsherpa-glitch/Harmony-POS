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

describe('menu api', () => {
  it('reads the menu with explicit columns only, filtered by store', async () => {
    const log: string[] = []
    const menu = await makeApi(fakeClient(log)).getMenu('store-1')
    const selects = log.filter((l) => l.startsWith('select:'))
    expect(selects.length).toBe(7)
    expect(selects.join()).not.toMatch(/\*/)
    expect(menu.items).toEqual([])
  })
  it('sends meal steps and extras to save_item', async () => {
    const calls: any[] = []
    const db: any = { rpc: (fn: string, args: object) => { calls.push([fn, args]); return Promise.resolve({ data: 'id1', error: null }) } }
    await makeApi(db).saveItem('s1', {
      id: null, category_id: 'c1', name: ' Burger Meal ', kind: 'meal', price_ore: 9900, active: true, sort: 1,
      group_ids: [], slots: [{ name: 'Drink', options: [{ item_id: 'coke', price_ore: 500 }] }],
    })
    expect(calls[0][0]).toBe('save_item')
    expect(calls[0][1]).toMatchObject({ p_store: 's1', p_id: null, p_kind: 'meal', p_price_ore: 9900, p_name: 'Burger Meal',
      p_slots: [{ name: 'Drink', options: [{ item_id: 'coke', price_ore: 500 }] }] })
  })
  it('sends no meal steps for a normal item', async () => {
    const calls: any[] = []
    const db: any = { rpc: (fn: string, args: object) => { calls.push([fn, args]); return Promise.resolve({ data: 'id1', error: null }) } }
    await makeApi(db).saveItem('s1', { id: 'x', category_id: 'c1', name: 'Fries', kind: 'item', price_ore: 3000, active: true, sort: 1,
      group_ids: ['g1'], slots: [{ name: 'ignored', options: [] }] })
    expect(calls[0][1].p_slots).toBeNull()
    expect(calls[0][1].p_groups).toEqual(['g1'])
  })
})
