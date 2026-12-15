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
  role: string
  pin: string
  active: boolean
}

export function staffPayload(storeId: string, form: StaffForm) {
  return {
    p_store: storeId,
    p_staff: form.id ?? null,
    p_name: form.name.trim(),
    p_role: form.role,
    p_pin: form.pin.trim() === '' ? null : form.pin.trim(),
    p_active: form.active,
  }
}
