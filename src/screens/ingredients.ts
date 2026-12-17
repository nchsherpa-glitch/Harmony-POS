import type { Api, Membership } from '../api'
import { type Ingredient, type RecipeLine, type Unit, parseAmount, toBase, unitCost } from '../cost'
import { formatKr, krInput, parseKr } from '../money'
import { busy, esc, mount, showMessage } from '../ui'
import { skeleton, filterRows, listSearchBox, listSearchNone } from '../fx'

const UNIT_NAME: Record<Unit, string> = { g: 'kg', ml: 'l', pcs: 'piece' }

/** "120,00 kr. per kg", "2,00 kr. per piece" — what staff think in, not øre per gram. */
export function unitCostText(i: Ingredient): string {
  const per = i.unit === 'pcs' ? 1 : 1000
  return `${formatKr(Math.round(unitCost(i) * per))} per ${UNIT_NAME[i.unit]}`
}

/** How the pack is shown back in the form: 1000 g → 1 kg. */
function packForForm(i: Ingredient): { qty: number; unit: 'g' | 'kg' | 'ml' | 'l' | 'pcs' } {
  if (i.unit !== 'pcs' && i.pack_qty >= 1000 && i.pack_qty % 1000 === 0) return { qty: i.pack_qty / 1000, unit: i.unit === 'g' ? 'kg' : 'l' }
  return { qty: i.pack_qty, unit: i.unit }
}
const amountText = (n: number) => String(n).replace('.', ',')

/** Back office → Ingredients: what you buy, in what pack, for what price (excl. moms). */
export async function ingredientsScreen(api: Api, m: Membership) {
  const box = mount(skeleton('table'), 'office')
  let ings: Ingredient[] = []

  async function reload(notice = '', editing: Ingredient | null = null) {
    try { ings = await api.listIngredients(m.store_id) } catch (e) {
      box.innerHTML = '<div class="card narrow"><div class="msg error"></div></div>'
      return showMessage(box.querySelector('.msg'), (e as Error).message)
    }
    ings.sort((a, b) => a.name.localeCompare(b.name, 'da'))
    draw(notice, editing)
  }

  const ingSearch = { q: '' }

  function draw(notice: string, editing: Ingredient | null) {
    const pack = editing ? packForForm(editing) : { qty: 1, unit: 'kg' as const }
    box.innerHTML = `
      <div class="msg ${notice ? 'ok' : 'hidden'}">${esc(notice)}</div>
      <div class="menu-layout ing-layout">
        <div class="card">
          <h2>Ingredients</h2>
          <p class="hint">What you buy and what it costs you, without moms. Recipes on the Menu tab use these to work out the food cost of every sale.</p>
          ${ings.length > 1 ? listSearchBox('Search ingredients') : ''}
          ${ings.length ? `<table class="ing-table">
            <thead><tr><th>Name</th><th>Pack</th><th>Price</th><th>Cost</th><th></th></tr></thead>
            <tbody>${ings.map((i) => {
              const p = packForForm(i)
              return `<tr class="ing-row ${i.active ? '' : 'off'}">
                <td>${esc(i.name)}${i.active ? '' : ' <span class="muted">(off)</span>'}</td>
                <td>${esc(amountText(p.qty))} ${p.unit}</td>
                <td>${formatKr(i.pack_price_ore)}</td>
                <td>${unitCostText(i)}</td>
                <td style="text-align:right;white-space:nowrap"><button class="link" data-edit="${esc(i.id)}">Edit</button>
                  <button class="link" data-del="${esc(i.id)}">Delete</button></td>
              </tr>`
            }).join('')}</tbody></table>${listSearchNone()}` : '<p class="muted">No ingredients yet. Add the first one on the right, for example "Buff mince, 1 kg, 120 kr."</p>'}
          <div class="msg hidden" id="list-msg" role="alert"></div>
        </div>
        <form class="card" id="ing-form" novalidate>
          <h2>${editing ? 'Edit ' + esc(editing.name) : 'Add an ingredient'}</h2>
          <label for="ing-name">Name</label>
          <input id="ing-name" maxlength="60" value="${esc(editing?.name ?? '')}" placeholder="e.g. Buff mince" />
          <div class="row">
            <div><label for="ing-qty">Pack size</label><input id="ing-qty" inputmode="decimal" value="${esc(amountText(pack.qty))}" /></div>
            <div><label for="ing-unit">Unit</label><select id="ing-unit">${(['g', 'kg', 'ml', 'l', 'pcs'] as const).map((u) =>
              `<option value="${u}" ${u === pack.unit ? 'selected' : ''}>${u}</option>`).join('')}</select></div>
          </div>
          <label for="ing-price">Price (excl. moms)</label>
          <input id="ing-price" inputmode="decimal" value="${editing ? krInput(editing.pack_price_ore) : ''}" placeholder="e.g. 120 or 119,50" />
          <p class="hint">What one pack costs you, in kr.</p>
          <label class="check"><input type="checkbox" id="ing-active" ${editing?.active === false ? '' : 'checked'} /> In use</label>
          <button class="primary" type="submit">${editing ? 'Save' : 'Add ingredient'}</button>
          ${editing ? '<button class="link" type="button" id="ing-cancel">Cancel</button>' : ''}
          <div class="msg hidden" role="alert"></div>
        </form>
      </div>`
    filterRows(box, '.ing-table tbody tr', ingSearch)
    const form = box.querySelector<HTMLFormElement>('#ing-form')!
    box.querySelectorAll<HTMLButtonElement>('[data-edit]').forEach((b) =>
      b.addEventListener('click', () => draw('', ings.find((i) => i.id === b.dataset.edit)!)))
    box.querySelectorAll<HTMLButtonElement>('[data-del]').forEach((b) => b.addEventListener('click', () => {
      const i = ings.find((x) => x.id === b.dataset.del)!
      if (!confirm(`Delete ${i.name}?`)) return
      busy(b, box.querySelector('#list-msg'), async () => {
        await api.deleteIngredient(m.store_id, i.id)
        await reload(`Deleted ${i.name}.`)
      })
    }))
    form.querySelector('#ing-cancel')?.addEventListener('click', () => draw('', null))
    form.addEventListener('submit', (ev) => {
      ev.preventDefault()
      const v = (s: string) => form.querySelector<HTMLInputElement>(s)!.value
      busy(form.querySelector<HTMLButtonElement>('button[type=submit]')!, form.querySelector('.msg'), async () => {
        const name = v('#ing-name').trim()
        if (!name) throw new Error('Please type a name.')
        const qty = parseAmount(v('#ing-qty'))
        if (qty === null) throw new Error('Please type the pack size, for example 1 or 0,5.')
        const price = parseKr(v('#ing-price'))
        if (price === null || price <= 0) throw new Error('Please type what one pack costs, for example 120 or 119,50.')
        const base = toBase(qty, v('#ing-unit') as 'g' | 'kg' | 'ml' | 'l' | 'pcs')
        await api.saveIngredient(m.store_id, { id: editing?.id ?? null, name, unit: base.unit, pack_qty: base.qty, pack_price_ore: price,
          active: form.querySelector<HTMLInputElement>('#ing-active')!.checked })
        await reload(`Saved ${name}.`)
      })
    })
  }
  await reload()
}

export interface RecipeEditor {
  /** The lines as they will be saved; throws a plain message when a line is not filled in right. */
  read(): RecipeLine[]
  /** Food cost of one, in øre (unrounded); lines with a bad amount count 0. */
  cost(): number
  count(): number
}

/**
 * The recipe lines: ingredient, amount, unit, line cost, ×. `onChange` runs on every keystroke,
 * so the caller can update its cost line and hide or show the free-text box.
 */
export function recipeEditor(el: HTMLElement, start: RecipeLine[], ings: Ingredient[], onChange: () => void): RecipeEditor {
  let rows: { ingredient_id: string; qty: string }[] = start.map((l) => ({ ingredient_id: l.ingredient_id, qty: amountText(l.qty) }))
  const byId = (id: string) => ings.find((i) => i.id === id)
  const sorted = [...ings].sort((a, b) => a.name.localeCompare(b.name, 'da'))
  const lineCost = (r: { ingredient_id: string; qty: string }) => {
    const i = byId(r.ingredient_id), q = parseAmount(r.qty)
    return i && q !== null ? q * unitCost(i) : 0
  }
  el.innerHTML = `<div class="r-rows"></div>
    <button class="secondary small" type="button" id="add-line">+ Add ingredient</button>`
  const rowsEl = el.querySelector<HTMLElement>('.r-rows')!

  const refresh = (rowEl: HTMLElement, idx: number) => {
    const r = rows[idx], i = byId(r.ingredient_id)
    rowEl.querySelector('.r-unit')!.textContent = i?.unit ?? ''
    rowEl.querySelector('.r-cost')!.textContent = i && parseAmount(r.qty) !== null ? formatKr(Math.round(lineCost(r))) : ''
  }
  const draw = () => {
    rowsEl.innerHTML = rows.map((r, idx) => `
      <div class="r-row">
        <select class="r-ing" aria-label="Ingredient ${idx + 1}"><option value="">Choose…</option>${sorted
          .filter((i) => i.active || i.id === r.ingredient_id)
          .map((i) => `<option value="${esc(i.id)}" ${i.id === r.ingredient_id ? 'selected' : ''}>${esc(i.name)}${i.active ? '' : ' (off)'}</option>`).join('')}</select>
        <input class="r-qty" inputmode="decimal" placeholder="amount" value="${esc(r.qty)}" aria-label="Amount ${idx + 1}" />
        <span class="r-unit"></span>
        <span class="r-cost"></span>
        <button class="link r-del" type="button" aria-label="Remove line ${idx + 1}">×</button>
      </div>`).join('')
    rowsEl.querySelectorAll<HTMLElement>('.r-row').forEach((rowEl, idx) => {
      refresh(rowEl, idx)
      rowEl.querySelector<HTMLSelectElement>('.r-ing')!.addEventListener('change', (e) => {
        rows[idx].ingredient_id = (e.target as HTMLSelectElement).value; refresh(rowEl, idx); onChange()
      })
      rowEl.querySelector<HTMLInputElement>('.r-qty')!.addEventListener('input', (e) => {
        rows[idx].qty = (e.target as HTMLInputElement).value; refresh(rowEl, idx); onChange()
      })
      rowEl.querySelector('.r-del')!.addEventListener('click', () => { rows.splice(idx, 1); draw(); onChange() })
    })
  }
  el.querySelector('#add-line')!.addEventListener('click', () => {
    rows.push({ ingredient_id: '', qty: '' }); draw(); onChange()
    rowsEl.querySelector<HTMLSelectElement>('.r-row:last-child .r-ing')?.focus()
  })
  if (!ings.length) el.insertAdjacentHTML('afterbegin', '<p class="hint">Add ingredients on the Ingredients tab first.</p>')
  draw()

  return {
    count: () => rows.length,
    cost: () => rows.reduce((s, r) => s + lineCost(r), 0),
    read() {
      const out: RecipeLine[] = []
      rows.forEach((r, idx) => {
        if (!r.ingredient_id && !r.qty.trim()) return
        if (!r.ingredient_id) throw new Error(`Choose an ingredient on recipe line ${idx + 1}.`)
        const q = parseAmount(r.qty)
        if (q === null) throw new Error(`The amount of ${byId(r.ingredient_id)?.name ?? 'an ingredient'} isn't valid. Use for example 120 or 0,5.`)
        if (out.some((l) => l.ingredient_id === r.ingredient_id)) throw new Error(`${byId(r.ingredient_id)?.name} is in the recipe twice.`)
        out.push({ ingredient_id: r.ingredient_id, qty: q })
      })
      return out
    },
  }
}

