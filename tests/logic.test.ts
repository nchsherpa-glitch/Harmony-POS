import { describe, it, expect } from 'vitest'
import { isValidPin, pinResultMessage, canManageStaff, staffPayload, isValidCode, codeResultMessage, backOfficeError } from '../src/logic'

describe('isValidPin', () => {
  it('accepts 4 to 6 digits', () => {
    expect(isValidPin('1234')).toBe(true)
    expect(isValidPin('123456')).toBe(true)
  })
  it('rejects too short, too long, or letters', () => {
    expect(isValidPin('123')).toBe(false)
    expect(isValidPin('1234567')).toBe(false)
    expect(isValidPin('12a4')).toBe(false)
    expect(isValidPin('')).toBe(false)
  })
})

describe('pinResultMessage', () => {
  it('explains a lockout differently from a wrong PIN', () => {
    expect(pinResultMessage('locked')).toMatch(/locked/i)
    expect(pinResultMessage('locked')).toMatch(/5 minutes/)
    expect(pinResultMessage('invalid')).toMatch(/wrong PIN/i)
  })
})

describe('canManageStaff', () => {
  it('lets managers and owners in, not cashiers', () => {
    expect(canManageStaff('manager')).toBe(true)
    expect(canManageStaff('owner')).toBe(true)
    expect(canManageStaff('cashier')).toBe(false)
  })
})

describe('staffPayload', () => {
  it('sends a null PIN when left blank (keeps the old one)', () => {
    expect(staffPayload('s1', { id: 'x', name: ' Sam ', role: 'cashier', pin: '', active: true })).toEqual({
      p_store: 's1', p_staff: 'x', p_name: 'Sam', p_role: 'cashier', p_pin: null, p_active: true,
    })
  })
  it('sends null staff id for a new person', () => {
    expect(staffPayload('s1', { name: 'Ann', role: 'manager', pin: '4321', active: true }).p_staff).toBeNull()
  })
})

describe('codes', () => {
  it('accepts exactly 6 numbers', () => {
    expect(isValidCode('123456')).toBe(true)
    for (const bad of ['12345', '1234567', '12a456', '']) expect(isValidCode(bad)).toBe(false)
  })
  it('explains why a code was refused', () => {
    expect(codeResultMessage('paused')).toBe('Too many wrong codes. The till is paused for a moment — try again in a minute.')
    expect(codeResultMessage('use_code')).toBe('You already have a code. Use it on the first screen.')
    expect(codeResultMessage('invalid')).toBe('That code is not right. Please try again.')
  })
  it('says the back office closed instead of a raw refusal', () => {
    expect(backOfficeError('not allowed')).toBe('Back office closed — enter a manager code again.')
    expect(backOfficeError('only the owner can change settings')).toBe('only the owner can change settings')
    expect(backOfficeError('PIN must be set')).toBe('PIN must be set')
  })
})
