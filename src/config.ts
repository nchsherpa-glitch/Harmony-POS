// Reads the Supabase settings. Only the PUBLISHABLE key is allowed here.
export const SUPABASE_URL = 'https://dufebiwvpnubkzsmxtxn.supabase.co'

function looksSecret(key: string): boolean {
  if (key.startsWith('sb_secret_')) return true
  const parts = key.split('.')
  if (parts.length === 3) {
    try {
      const payload = JSON.parse(atob(parts[1].replace(/-/g, '+').replace(/_/g, '/')))
      return payload?.role === 'service_role'
    } catch {
      return false
    }
  }
  return false
}

export function readConfig(env: Record<string, string | undefined>): { url: string; key: string } {
  const key = (env.VITE_SUPABASE_PUBLISHABLE_KEY ?? '').trim()
  if (!key) {
    throw new Error('The publishable key is missing. Put VITE_SUPABASE_PUBLISHABLE_KEY in the .env file.')
  }
  if (looksSecret(key)) {
    throw new Error('That is a secret (service_role) key. Never use it in the app — use the publishable key instead.')
  }
  return { url: SUPABASE_URL, key }
}
