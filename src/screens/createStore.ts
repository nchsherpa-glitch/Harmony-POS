import type { Api } from '../api'
import { mount, busy } from '../ui'

export function createStoreScreen(api: Api, onCreated: () => void) {
  const root = mount(`
    <form class="card narrow" id="create">
      <h1>Create your store</h1>
      <p class="hint">Your account isn't linked to a store yet. Name your store and you'll become its owner.</p>
      <label for="store-name">Store name</label>
      <input id="store-name" maxlength="80" required placeholder="e.g. Harmony Café" />
      <button class="primary" type="submit">Create store</button>
      <div class="msg hidden" role="alert"></div>
    </form>`)
  const form = root.querySelector<HTMLFormElement>('#create')!
  form.addEventListener('submit', (ev) => {
    ev.preventDefault()
    const name = root.querySelector<HTMLInputElement>('#store-name')!.value
    busy(form.querySelector('button')!, form.querySelector('.msg'), async () => {
      if (!name.trim()) throw new Error('Please type a store name.')
      await api.createStore(name)
      onCreated()
    })
  })
}
