import type { Api } from '../api'
import { mount, busy } from '../ui'

export function signInScreen(api: Api, onSignedIn: () => void) {
  const root = mount(`
    <form class="card narrow" id="signin">
      <h1>Sign in</h1>
      <p class="hint">Use the email and password of your store account.</p>
      <label for="email">Email</label>
      <input id="email" type="email" autocomplete="username" required />
      <label for="password">Password</label>
      <input id="password" type="password" autocomplete="current-password" required />
      <button class="primary" type="submit">Sign in</button>
      <div class="msg hidden" role="alert"></div>
    </form>`)
  const form = root.querySelector<HTMLFormElement>('#signin')!
  form.addEventListener('submit', (ev) => {
    ev.preventDefault()
    const email = root.querySelector<HTMLInputElement>('#email')!.value
    const password = root.querySelector<HTMLInputElement>('#password')!.value
    busy(form.querySelector('button')!, form.querySelector('.msg'), async () => {
      await api.signIn(email, password)
      onSignedIn()
    })
  })
  root.querySelector<HTMLInputElement>('#email')!.focus()
}
