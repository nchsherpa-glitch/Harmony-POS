import './style.css'
import { readConfig } from './config'

const app = document.getElementById('app')!
try {
  readConfig(import.meta.env)
  app.innerHTML = '<div class="card narrow"><h1>Harmony POS</h1><p class="hint">Loading…</p></div>'
} catch (e) {
  app.innerHTML = `<div class="card narrow"><h1>Setup needed</h1><div class="msg error"></div></div>`
  app.querySelector('.msg')!.textContent = (e as Error).message
}
