import type { Api, Membership } from '../api'
import { busy, esc, mount, showMessage } from '../ui'

const tick = (ok: boolean) => `<span class="check ${ok ? 'ok' : 'no'}">${ok ? '✓' : '✗'}</span>`

/** Back office: is SumUp ready, and pair or remove the Solo card reader. */
export async function cardReaderScreen(api: Api, m: Membership) {
  mount('<div class="card"><p class="hint">Checking card payments…</p></div>', 'office')
  let st
  try {
    st = await api.cardStatus(m.store_id)
  } catch (e) {
    mount('<div class="card"><h1>Card reader</h1><div class="msg error"></div></div>', 'office')
    showMessage(document.querySelector('#office .msg'), (e as Error).message)
    return
  }
  const vaultOk = st.key_set && st.merchant_set
  const root = mount(`
    <div class="card form-page">
      <h1>Card reader</h1>
      <p class="hint">Card payments go through SumUp. The SumUp key is kept only in the Supabase Vault, never in this app.</p>
      <ul class="checklist">
        <li>${tick(st.key_set)} SumUp key in the Vault <span class="muted">(name: sumup_api_key)</span></li>
        <li>${tick(st.merchant_set)} SumUp merchant code in the Vault <span class="muted">(name: sumup_merchant_code)</span></li>
        <li>${tick(!!st.reader_id)} Card reader paired${st.reader_id ? `: <b>${esc(st.reader_name)}</b>` : ''}</li>
      </ul>
      ${vaultOk ? '' : `<div class="msg error">Ask the owner to add the two secrets in the Supabase dashboard:
        Integrations → Vault → Secrets → Add new secret. Then come back here.</div>`}
      ${st.reader_id ? `
        <button class="secondary" id="remove">Remove this reader</button>
        <p class="hint">To use a different reader, remove this one and pair the new one.</p>` : `
        <form id="pair" novalidate>
          <h2>Pair the SumUp Solo</h2>
          <p class="hint">On the Solo (logged out): <b>Connections → API → Connect</b>. It shows a pairing code for 5 minutes.
            When testing without a reader, use Virtual Solo in your browser.</p>
          <label for="code">Pairing code</label>
          <input id="code" autocomplete="off" autocapitalize="characters" placeholder="e.g. 4WLFDSBF" ${vaultOk ? '' : 'disabled'} />
          <label for="rname">Name for this reader</label>
          <input id="rname" value="Counter" maxlength="40" ${vaultOk ? '' : 'disabled'} />
          <button class="primary" type="submit" ${vaultOk ? '' : 'disabled'}>Pair reader</button>
        </form>`}
      <div class="msg hidden" role="alert"></div>
    </div>`, 'office')
  const msg = root.querySelector('.msg.hidden')
  root.querySelector<HTMLFormElement>('#pair')?.addEventListener('submit', (ev) => {
    ev.preventDefault()
    const code = root.querySelector<HTMLInputElement>('#code')!.value
    const name = root.querySelector<HTMLInputElement>('#rname')!.value
    if (!code.trim()) return showMessage(msg, 'Type the pairing code shown on the reader.')
    busy(root.querySelector<HTMLButtonElement>('#pair button')!, msg, async () => {
      await api.pairReader(m.store_id, code, name)
      cardReaderScreen(api, m)
    })
  })
  root.querySelector<HTMLButtonElement>('#remove')?.addEventListener('click', (ev) => {
    if (!confirm('Remove this card reader? Card payments stop until a reader is paired again.')) return
    busy(ev.currentTarget as HTMLButtonElement, msg, async () => {
      await api.removeReader(m.store_id, st.reader_id!)
      cardReaderScreen(api, m)
    })
  })
}
