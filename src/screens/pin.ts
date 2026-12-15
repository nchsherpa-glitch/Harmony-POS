import type { Api, Membership } from '../api'
import { mount } from '../ui'

export function pinScreen(_api: Api, m: Membership) {
  mount(`<div class="card narrow"><h1>${m.store_name}</h1><p class="hint">PIN screen coming next.</p></div>`)
}
