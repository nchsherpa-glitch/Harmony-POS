import { describe, it, expect } from 'vitest'
import { makeApi, SessionExpired, STAFF_COLUMNS } from '../src/api'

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
    expect(STAFF_COLUMNS).toBe('id, store_id, display_name, role, role_id, active')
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

describe('selling api', () => {
  it('turns an expired staff ticket into a SessionExpired error', async () => {
    const { SessionExpired } = await import('../src/api')
    const db: any = { rpc: () => Promise.resolve({ data: null, error: { message: 'your PIN sign-in has expired; please enter your PIN again' } }) }
    await expect(makeApi(db).createSale('t', 'takeaway', [])).rejects.toBeInstanceOf(SessionExpired)
  })
  it('sends the ticket, eat in/takeaway and lines to create_sale', async () => {
    const calls: any[] = []
    const db: any = { rpc: (fn: string, a: any) => { calls.push([fn, a]); return Promise.resolve({ data: { sale_id: 's', order_no: 1, total_ore: 100, vat_ore: 20 }, error: null }) } }
    const r = await makeApi(db).createSale('tok', 'eat_in', [{ item_id: 'x', qty: 1 }])
    expect(calls[0]).toEqual(['create_sale', { p_token: 'tok', p_dine: 'eat_in', p_lines: [{ item_id: 'x', qty: 1 }], p_discounts: [] }])
    expect(r.order_no).toBe(1)
  })
})

describe('kitchen api', () => {
  it('reads tickets through the checked kitchen lookup, with the PIN ticket', async () => {
    const calls: any[] = []
    const rows = [{ sale_id: 'a', status: 'new', updated_at: 'x', order_no: 1, dine: 'takeaway', paid_at: '2026-12-15T12:00:00Z', lines: [] }]
    const db: any = { rpc: (fn: string, a: object) => { calls.push([fn, a]); return Promise.resolve({ data: rows, error: null }) } }
    const t = await makeApi(db).getKitchenTickets('tok', '2026-12-15T00:00:00Z')
    expect(calls).toEqual([['kitchen_orders', { p_token: 'tok', p_since: '2026-12-15T00:00:00Z' }]])
    expect(t).toEqual([{ ...rows[0], channel: 'till', customer_name: null, pickup_at: null }])
  })
  it('fills the prep target and ingredients used when an older database leaves them out', async () => {
    const db: any = { rpc: () => Promise.resolve({ data: { business_day: '2026-12-16', items: [] }, error: null }) }
    expect(await makeApi(db).kitchenToday('tok')).toEqual({ business_day: '2026-12-16', items: [], target_min: 10, used: [],
      online: { state: 'open', delay_min: 0, reopens_at: null, earliest_pickup: null, slot_max: 3 } })
  })
  it('turns ingredient amounts into numbers', async () => {
    const used = [{ ingredient_id: 'i', name: 'Bacon', unit: 'g', qty: '30.000' }]
    const db: any = { rpc: () => Promise.resolve({ data: { business_day: 'd', items: [], target_min: 12, used }, error: null }) }
    const r = await makeApi(db).kitchenToday('tok')
    expect(r.target_min).toBe(12)
    expect(r.used).toEqual([{ ingredient_id: 'i', name: 'Bacon', unit: 'g', qty: 30 }])
  })
  it('changes the prep target with the kitchen sign-in', async () => {
    const calls: any[] = []
    const db: any = { rpc: (fn: string, a: object) => { calls.push([fn, a]); return Promise.resolve({ data: 12, error: null }) } }
    expect(await makeApi(db).setKitchenTarget('tok', 12)).toBe(12)
    expect(calls).toEqual([['set_kitchen_target', { p_token: 'tok', p_minutes: 12 }]])
  })
  it('passes the online status through', async () => {
    const online = { state: 'paused', delay_min: 0, reopens_at: '2026-12-17T17:45:00Z', earliest_pickup: null, slot_max: 4 }
    const db: any = { rpc: () => Promise.resolve({ data: { business_day: 'd', items: [], target_min: 12, used: [], online }, error: null }) }
    expect((await makeApi(db).kitchenToday('tok')).online).toEqual(online)
  })
  it('opens, delays, pauses or closes online orders with the sign-in', async () => {
    const calls: any[] = []
    const st = { state: 'paused', delay_min: 0, reopens_at: 'x', earliest_pickup: null, slot_max: 3 }
    const db: any = { rpc: (fn: string, a: object) => { calls.push([fn, a]); return Promise.resolve({ data: st, error: null }) } }
    expect(await makeApi(db).setOnlineStatus('tok', 'pause', 30)).toEqual(st)
    await makeApi(db).setOnlineStatus('tok', 'close_today')
    expect(calls).toEqual([['set_online_status', { p_token: 'tok', p_action: 'pause', p_minutes: 30 }],
      ['set_online_status', { p_token: 'tok', p_action: 'close_today', p_minutes: null }]])
  })
  it('sets the online orders per 15 minutes for the shop', async () => {
    const calls: any[] = []
    const db: any = { rpc: (fn: string, a: object) => { calls.push([fn, a]); return Promise.resolve({ data: 5, error: null }) } }
    expect(await makeApi(db).setOnlineSlotMax('s1', 5)).toBe(5)
    expect(calls).toEqual([['set_online_slot_max', { p_store: 's1', p_max: 5 }]])
  })
  it('fills in till defaults for kitchen tickets from before online orders', async () => {
    const t = { sale_id: 's', status: 'new', updated_at: 'u', order_no: 1, dine: 'eat_in', paid_at: 'p', lines: [] }
    const db: any = { rpc: () => Promise.resolve({ data: [t], error: null }) }
    expect(await makeApi(db).getKitchenTickets('tok', 'x')).toEqual([{ ...t, channel: 'till', customer_name: null, pickup_at: null }])
  })
  it('sends the PIN ticket with status changes and maps an expired ticket', async () => {
    const calls: any[] = []
    const db: any = { rpc: (fn: string, args: object) => { calls.push([fn, args]); return Promise.resolve({ data: null, error: { message: 'your PIN sign-in has expired; please enter your PIN again' } }) } }
    await expect(makeApi(db).setTicketStatus('tok', 'sale1', 'done')).rejects.toBeInstanceOf(SessionExpired)
    expect(calls[0]).toEqual(['set_ticket_status', { p_token: 'tok', p_sale: 'sale1', p_status: 'done' }])
  })
})

describe('Z report at the till', () => {
  it('asks the checked lookup with the PIN sign-in and turns big totals into numbers', async () => {
    const calls: any[] = []
    const z = { id: 'z1', z_no: 3, grand_sales_ore: '120000', grand_refunds_ore: '500', report: {} }
    const db: any = { rpc: (fn: string, a: object) => { calls.push([fn, a]); return Promise.resolve({ data: z, error: null }) } }
    const r = await makeApi(db).getTillZ('tok', 'z1')
    expect(calls).toEqual([['till_z_report', { p_token: 'tok', p_z: 'z1' }]])
    expect(r.z_no).toBe(3)
    expect(r.grand_sales_ore).toBe(120000)
    expect(r.grand_refunds_ore).toBe(500)
  })
})

describe('card api', () => {
  it('sends only ids to the card functions, never amounts or SumUp keys', async () => {
    const calls: any[] = []
    const db: any = { rpc: (fn: string, args: object) => { calls.push([fn, args]); return Promise.resolve({ data: { attempt_id: 'a1', status: 'pending', message: '' }, error: null }) } }
    const api = makeApi(db)
    await api.cardStart('tok', 'sale1')
    await api.cardCheck('tok', 'a1')
    await api.cardCancel('tok', 'a1')
    await api.pairReader('s1', ' abcd1234 ', ' Counter ')
    expect(calls).toEqual([
      ['card_start', { p_token: 'tok', p_sale: 'sale1' }],
      ['card_check', { p_token: 'tok', p_attempt: 'a1' }],
      ['card_cancel', { p_token: 'tok', p_attempt: 'a1' }],
      ['card_pair_reader', { p_store: 's1', p_code: 'abcd1234', p_name: 'Counter' }],
    ])
  })
  it('reads unfinished card payments through the checked lookup', async () => {
    const calls: any[] = []
    const rows = [{ id: 'a', sale_id: 's', amount_ore: 6500, created_at: 'x', order_no: 4 }]
    const db: any = { rpc: (fn: string, a: object) => { calls.push([fn, a]); return Promise.resolve({ data: rows, error: null }) } }
    expect(await makeApi(db).openCardAttempts('s1')).toEqual(rows)
    expect(calls).toEqual([['open_card_attempts', { p_store: 's1' }]])
  })
})

describe('end of day api', () => {
  it('sends only the cash count and approval to close_day, never any totals', async () => {
    const calls: any[] = []
    const db: any = { rpc: (fn: string, args: object) => { calls.push([fn, args]); return Promise.resolve({ data: { ok: true, z_id: 'z1', z_no: 1 }, error: null }) } }
    const r = await makeApi(db).closeDay('tok', { counted_ore: 112000, to_bank_ore: 12000, reason: ' Wrong change ', manager_id: 'm1', manager_pin: '2222', starting_ore: null })
    expect(r).toEqual({ ok: true, z_id: 'z1', z_no: 1 })
    expect(calls[0]).toEqual(['close_day', { p_token: 'tok', p_counted_ore: 112000, p_to_bank_ore: 12000, p_reason: 'Wrong change',
      p_manager: 'm1', p_manager_pin: '2222', p_starting_ore: null }])
  })
  it('maps an expired PIN ticket on the X report', async () => {
    const db: any = { rpc: () => Promise.resolve({ data: null, error: { message: 'your PIN sign-in has expired; please enter your PIN again' } }) }
    await expect(makeApi(db).xReport('tok')).rejects.toBeInstanceOf(SessionExpired)
  })
  it('saves settings only through save_settings', async () => {
    const calls: any[] = []
    const db: any = { rpc: (fn: string, args: object) => { calls.push([fn, args]); return Promise.resolve({ data: null, error: null }) } }
    await makeApi(db).saveSettings('s1', { name: 'Z', address: 'A', cvr: '12345678', phone: '', header: '', footer: 'Tak', tax_rate: 25, day_close: '04:00' })
    expect(calls).toEqual([['save_settings', { p_store: 's1', p_name: 'Z', p_address: 'A', p_cvr: '12345678', p_phone: '', p_header: '',
      p_footer: 'Tak', p_tax_rate: 25, p_day_close: '04:00' }]])
  })
  it('reads Z reports with explicit columns', async () => {
    const log: string[] = []
    const q: any = {
      select(c: string) { log.push('select:' + c); return q },
      eq(c: string, v: string) { log.push(`eq:${c}=${v}`); return q },
      order() { return Promise.resolve({ data: [{ id: 'z', z_no: 2, net_ore: 22900 }], error: null }) },
    }
    const r = await makeApi({ from: () => q } as any).listZ('s1')
    expect(log.join()).not.toMatch(/\*/)
    expect(log).toContain('eq:store_id=s1')
    expect(r[0].net_ore).toBe(22900)
  })
})

describe('code sign-in api', () => {
  function rec(data: unknown = null) {
    const calls: any[] = []
    const db: any = { rpc: (fn: string, args: object) => { calls.push([fn, args]); return Promise.resolve({ data, error: null }) } }
    return { calls, api: makeApi(db) }
  }
  it('signs in by code with only the shop and the code, and returns the first row', async () => {
    const { calls, api } = rec([{ ok: true, token: 't', member_id: 'a', member_name: 'Ann', member_role: 'cashier', reason: 'ok' }])
    const r = await api.startSessionByCode('s1', '111111')
    expect(calls).toEqual([['start_staff_session_by_code', { p_store: 's1', p_code: '111111' }]])
    expect(r.member_name).toBe('Ann')
  })
  it('treats an empty answer as a wrong code', async () => {
    const r = await rec([]).api.startSessionByCode('s1', '111111')
    expect(r).toMatchObject({ ok: false, token: null, reason: 'invalid' })
  })
  it('lists who still needs a code', async () => {
    const { calls, api } = rec([{ id: 'e', display_name: 'Eve' }])
    expect(await api.staffWithoutCode('s1')).toEqual([{ id: 'e', display_name: 'Eve' }])
    expect(calls).toEqual([['staff_without_code', { p_store: 's1' }]])
  })
  it('sets your own code, opens and closes the back office', async () => {
    const { calls, api } = rec()
    await api.setOwnCode('tok', '555555')
    await api.openBackOffice('tok')
    await api.closeBackOffice('s1')
    expect(calls).toEqual([['set_own_code', { p_token: 'tok', p_code: '555555' }], ['open_back_office', { p_token: 'tok' }],
      ['close_back_office', { p_store: 's1' }]])
  })
  it('maps an expired sign-in when setting a code', async () => {
    const db: any = { rpc: () => Promise.resolve({ data: null, error: { message: 'your PIN sign-in has expired; please enter your PIN again' } }) }
    await expect(makeApi(db).setOwnCode('tok', '555555')).rejects.toBeInstanceOf(SessionExpired)
  })
})

describe('back office refusals', () => {
  it('says the back office closed when the database answers not allowed', async () => {
    const db: any = { rpc: () => Promise.resolve({ data: null, error: { message: 'not allowed' } }) }
    await expect(makeApi(db).setItemActive('s1', 'i1', false)).rejects.toThrow('Back office closed — enter a manager code again.')
  })
})

describe('codes that are taken', () => {
  const answer = (data: unknown) => makeApi({ rpc: () => Promise.resolve({ data, error: null }) } as any)
  it('says the code is taken when saving staff saved nothing', async () => {
    await expect(answer(null).saveStaff({ p_store: 's1', p_staff: null, p_name: 'Gus', p_role_id: 'r1', p_pin: '222222', p_active: true }))
      .rejects.toThrow('That code is already taken.')
  })
  it('says the code is taken, or the till is paused, when choosing your own code', async () => {
    await expect(answer('taken').setOwnCode('tok', '222222')).rejects.toThrow('That code is already taken.')
    await expect(answer('paused').setOwnCode('tok', '222222')).rejects.toThrow(/Too many wrong codes/)
    await expect(answer('ok').setOwnCode('tok', '555555')).resolves.toBeUndefined()
  })
})

describe('discounts api', () => {
  const rec = (data: unknown = null) => {
    const calls: any[] = []
    const db: any = { rpc: (fn: string, args: object) => { calls.push([fn, args]); return Promise.resolve({ data, error: null }) } }
    return { calls, api: makeApi(db) }
  }
  it('sends the discounts with the order', async () => {
    const { calls, api } = rec({ sale_id: 's', order_no: 1, total_ore: 100, vat_ore: 20, discount_ore: 5 })
    await api.createSale('tok', 'eat_in', [{ item_id: 'i', qty: 1 }], [{ source: 'voucher', code: 'HV-AAAA-BBBB' }])
    expect(calls[0]).toEqual(['create_sale', { p_token: 'tok', p_dine: 'eat_in', p_lines: [{ item_id: 'i', qty: 1 }],
      p_discounts: [{ source: 'voucher', code: 'HV-AAAA-BBBB' }] }])
  })
  it('sends an empty list when there are no discounts', async () => {
    const { calls, api } = rec({})
    await api.createSale('tok', 'takeaway', [])
    expect(calls[0][1].p_discounts).toEqual([])
  })
  it('checks vouchers with the right arguments', async () => {
    const { calls, api } = rec({ ok: false, reason: 'expired' })
    expect(await api.checkVoucher('tok', ' hv-aaaa-bbbb ')).toEqual({ ok: false, reason: 'expired' })
    expect(calls).toEqual([['check_voucher', { p_token: 'tok', p_code: 'hv-aaaa-bbbb' }]])
  })
  it('has no way to make up a discount at the till: only ready-made discounts and vouchers', () => {
    const { api } = rec(null)
    expect('approveDiscount' in api).toBe(false)
  })
  it('saves discounts and vouchers through the database functions', async () => {
    const { calls, api } = rec('id1')
    await api.saveDiscount('s1', { id: null, name: ' Student ', kind: 'percent', value: 10, applies: 'order', active: true })
    await api.saveVoucher('s1', { id: null, name: 'Party', kind: 'amount', value: 5000, max_uses: null, valid_until: '2027-01-31', active: true })
    await api.voucherCode('s1', 'v1')
    await api.listVouchers('s1')
    expect(calls.map((c) => c[0])).toEqual(['save_discount', 'save_voucher', 'voucher_code', 'list_vouchers'])
    expect(calls[0][1]).toEqual({ p_store: 's1', p_id: null, p_name: 'Student', p_kind: 'percent', p_value: 10, p_applies: 'order', p_active: true })
    expect(calls[1][1]).toEqual({ p_store: 's1', p_id: null, p_name: 'Party', p_kind: 'amount', p_value: 5000, p_max_uses: null,
      p_valid_until: '2027-01-31', p_active: true })
  })
  it('reads discounts with explicit columns', async () => {
    const log: string[] = []
    await makeApi(fakeClient(log)).listDiscounts('store-1')
    expect(log).toContain('from:discounts')
    expect(log.join()).not.toMatch(/\*/)
  })
})

describe('kitchen extras api', () => {
  const rec = (data: unknown = null) => {
    const calls: any[] = []
    const db: any = { rpc: (fn: string, args: object) => { calls.push([fn, args]); return Promise.resolve({ data, error: null }) } }
    return { calls, api: makeApi(db) }
  }
  it('saves the ingredients of a normal item right after the item', async () => {
    const { calls, api } = rec('id1')
    await api.saveItem('s1', { id: null, category_id: 'c1', name: 'Classic', kind: 'item', price_ore: 6500, active: true, sort: 1,
      group_ids: [], slots: [], ingredients: ' Beef, cheddar ' })
    expect(calls.map((c) => c[0])).toEqual(['save_item', 'set_item_ingredients'])
    expect(calls[1][1]).toEqual({ p_store: 's1', p_item: 'id1', p_text: 'Beef, cheddar' })
  })
  it('leaves ingredients alone when the form has none (meal deals)', async () => {
    const { calls, api } = rec('id1')
    await api.saveItem('s1', { id: 'm', category_id: 'c1', name: 'Meal', kind: 'meal', price_ore: 9000, active: true, sort: 1,
      group_ids: [], slots: [{ name: 'Drink', options: [] }] })
    expect(calls.map((c) => c[0])).toEqual(['save_item'])
  })
  it("asks today's counts with the kitchen sign-in only", async () => {
    const { calls, api } = rec({ business_day: '2026-12-16', items: [{ item_id: 'a', qty: 3 }] })
    expect(await api.kitchenToday('tok')).toEqual({ business_day: '2026-12-16', items: [{ item_id: 'a', qty: 3 }], target_min: 10, used: [],
      online: { state: 'open', delay_min: 0, reopens_at: null, earliest_pickup: null, slot_max: 3 } })
    expect(calls).toEqual([['kitchen_today', { p_token: 'tok' }]])
  })
  it('reads ingredients with the menu and the item of each kitchen line', async () => {
    const log: string[] = []
    await makeApi(fakeClient(log)).getMenu('store-1')
    expect(log.join()).toMatch(/select:id, category_id, name, kind, price_ore, sort, active, ingredients/)
  })
})

describe('gift card api', () => {
  const rec = (answer: unknown) => {
    const calls: any[] = []
    const db: any = { rpc: (fn: string, a: object) => { calls.push([fn, a]); return Promise.resolve({ data: answer, error: null }) } }
    return { calls, api: makeApi(db) }
  }
  it('sends the code as typed (the database reads it) and only ids otherwise', async () => {
    const { calls, api } = rec({ ok: true })
    await api.payGiftCard('tok', 'sale1', ' hgc 7k4m-q2xd ')
    await api.checkGiftCard('tok', 'HGC-7K4M-Q2XD')
    await api.giftCardCodesForSale('tok', 'sale1')
    await api.findGiftCard('store1', '7K4MQ2XD')
    await api.setGiftCard('store1', 'card1', false, '2030-01-01')
    expect(calls).toEqual([
      ['pay_giftcard', { p_token: 'tok', p_sale: 'sale1', p_code: 'hgc 7k4m-q2xd' }],
      ['check_gift_card', { p_token: 'tok', p_code: 'HGC-7K4M-Q2XD' }],
      ['gift_card_codes_for_sale', { p_token: 'tok', p_sale: 'sale1' }],
      ['find_gift_card_admin', { p_store: 'store1', p_code: '7K4MQ2XD' }],
      ['set_gift_card', { p_store: 'store1', p_card: 'card1', p_active: false, p_valid_until: '2030-01-01' }],
    ])
  })
  it('gives an empty list when there are no codes, and null when no card is found', async () => {
    expect(await rec(null).api.giftCardCodesForSale('tok', 's')).toEqual([])
    expect(await rec(null).api.findGiftCard('s', 'x')).toBeNull()
  })
  it('a receipt shows each gift card paid with, its last 4 and what is left on it', async () => {
    const calls: any[] = []
    const detail = { sale: { id: 's1', vat_rate: '25.00', kind: 'sale' }, lines: [], discounts: [], refunds: [], sold_cards: [], gift_returned: [],
      payments: [{ method: 'giftcard', amount_ore: 3000, external_ref: 'c1' }, { method: 'cash', amount_ore: 500, external_ref: null }],
      gift_cards: [{ id: 'c1', code_last4: 'Q2XD', balance_ore: 7000 }] }
    const db: any = { rpc: (fn: string, a: object) => { calls.push([fn, a]); return Promise.resolve({ data: detail, error: null }) } }
    const s = await makeApi(db).getSale('s1', { storeId: 'st', token: 'tok' })
    expect(calls).toEqual([['order_detail', { p_store: 'st', p_sale: 's1', p_token: 'tok' }]])
    expect(s.payments[0]).toMatchObject({ method: 'giftcard', last4: 'Q2XD', balance_ore: 7000 })
    expect(s.payments[1].last4).toBeUndefined()
    expect(s.vat_rate).toBe(25)
    expect(s.sold_cards).toBeUndefined()
  })
})

describe('order details', () => {
  it('the back office reads an order for the shop, without a till sign-in', async () => {
    const calls: any[] = []
    const detail = { sale: { id: 'r1' }, lines: [], payments: [], discounts: [], gift_cards: [], sold_cards: [], gift_returned: [{ card_id: 'c1', amount_ore: 2000 }],
      refunds: [{ sale_id: 'r1', original_sale_id: 's1' }, { sale_id: 'r2', original_sale_id: 's1' }] }
    const db: any = { rpc: (fn: string, a: object) => { calls.push([fn, a]); return Promise.resolve({ data: detail, error: null }) } }
    const api = makeApi(db)
    expect((await api.getRefunds({ refund: 'r1' }, { storeId: 'st' })).map((r) => r.sale_id)).toEqual(['r1'])
    expect((await api.getRefunds({ original: 's1' }, { storeId: 'st' })).length).toBe(2)
    expect([...(await api.giftReturned('s1', { storeId: 'st' }))]).toEqual([['c1', 2000]])
    expect(calls[0]).toEqual(['order_detail', { p_store: 'st', p_sale: 'r1' }])
  })
})

describe('menu colours api', () => {
  const rec = (data: unknown = null) => {
    const calls: any[] = []
    const db: any = { rpc: (fn: string, args: object) => { calls.push([fn, args]); return Promise.resolve({ data, error: null }) } }
    return { calls, api: makeApi(db) }
  }
  const item = { id: 'i1', category_id: 'c1', name: 'Classic', kind: 'item' as const, price_ore: 6500, active: true, sort: 1, group_ids: [], slots: [] }
  it('sets the category colour after saving the category', async () => {
    const { calls, api } = rec('c9')
    await api.saveCategory('s1', { id: null, name: 'Burgers', sort: 1, active: true, colour: 'red' })
    expect(calls.map((c) => c[0])).toEqual(['save_category', 'set_category_colour'])
    expect(calls[1][1]).toEqual({ p_store: 's1', p_category: 'c9', p_colour: 'red' })
  })
  it('clears an item colour with null ("Same as category")', async () => {
    const { calls, api } = rec('i1')
    await api.saveItem('s1', { ...item, colour: null })
    expect(calls.map((c) => c[0])).toEqual(['save_item', 'set_item_colour'])
    expect(calls[1][1]).toEqual({ p_store: 's1', p_item: 'i1', p_colour: null })
  })
  it('leaves colours alone when the form does not send one', async () => {
    const { calls, api } = rec('i1')
    await api.saveItem('s1', item)
    await api.saveCategory('s1', { id: 'c1', name: 'Burgers', sort: 1, active: true })
    expect(calls.map((c) => c[0])).toEqual(['save_item', 'save_category'])
  })
})

describe('roles api', () => {
  it('reads roles with named columns and saves through the owner-only functions', async () => {
    const log: string[] = []
    const calls: any[] = []
    const db: any = {
      from: (t: string) => { log.push('from:' + t); const q: any = { select: (c: string) => { log.push('select:' + c); return q }, eq: () => q,
        order: () => Promise.resolve({ data: [{ id: 'r', name: 'Cashier', kind: 'custom', perms: ['orders_today'], sort: 2 }], error: null }) }; return q },
      rpc: (fn: string, args: object) => { calls.push([fn, args]); return Promise.resolve({ data: 'new', error: null }) },
    }
    const api = makeApi(db)
    expect((await api.listRoles('s1'))[0].perms).toEqual(['orders_today'])
    expect(log).toEqual(['from:roles', 'select:id, name, kind, perms, sort'])
    await api.saveRole('s1', { id: null, name: ' Shift lead ', perms: ['bo_history'] })
    await api.deleteRole('s1', 'r9')
    expect(calls).toEqual([['save_role', { p_store: 's1', p_id: null, p_name: 'Shift lead', p_perms: ['bo_history'] }],
      ['delete_role', { p_store: 's1', p_id: 'r9' }]])
  })
})
