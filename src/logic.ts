// Simple rules with no screen or network code, so they are easy to test.

export type StaffRole = 'cashier' | 'manager' | 'owner'
export type MemberRole = 'owner' | 'manager' | 'till'

export function isValidPin(pin: string): boolean {
  return /^[0-9]{4,6}$/.test(pin)
}

export function pinResultMessage(reason: string): string {
  if (reason === 'locked') {
    return 'This person is locked after 5 wrong PINs. Wait 5 minutes and try again, or ask a manager to set a new PIN.'
  }
  return 'Wrong PIN. Please try again.'
}

export function canManageStaff(staffRole: string): boolean {
  return staffRole === 'manager' || staffRole === 'owner'
}

export interface StaffForm {
  id?: string
  name: string
  role_id: string
  pin: string
  active: boolean
}

export function staffPayload(storeId: string, form: StaffForm) {
  return {
    p_store: storeId,
    p_staff: form.id ?? null,
    p_name: form.name.trim(),
    p_role_id: form.role_id,
    p_pin: form.pin.trim() === '' ? null : form.pin.trim(),
    p_active: form.active,
  }
}

/** A sign-in code is exactly 6 numbers. */
export function isValidCode(code: string): boolean {
  return /^[0-9]{6}$/.test(code)
}

export function codeResultMessage(reason: string): string {
  if (reason === 'paused') return 'Too many wrong codes. The till is paused for a moment — try again in a minute.'
  if (reason === 'use_code') return 'You already have a code. Use it on the first screen.'
  return 'That code is not right. Please try again.'
}

/** The database answers "not allowed" when the back office was closed or timed out on this till. */
export function backOfficeError(message: string): string {
  return /not allowed/.test(message) ? 'Back office closed — enter a manager code again.' : message
}
