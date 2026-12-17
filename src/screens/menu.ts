import { COLOURS } from '../tileColour'
import type { Api, Category, ExtraDraft, ExtrasGroup, ItemDraft, Membership, Menu, MenuItem } from '../api'
import { formatKr, krInput, parseKr } from '../money'
import { busy, esc, mount as mountApp, showMessage } from '../ui'
import { filterRows, instant, listSearchBox, listSearchNone } from '../fx'
import { type Ingredient, type RecipeLine, costLine } from '../cost'
import { recipeEditor } from './ingredients'

const mount = (html: string) => mountApp(html, 'office')
const byId = <T extends { id: string }>(list: T[], id: string) => list.find((x) => x.id === id)

export async function menuScreen(api: Api, m: Membership) {
  let menu: Menu
  let currentCat: string | null = null
  let ings: Ingredient[] = []
  let recipes: { items: Record<string, RecipeLine[]>; modifiers: Record<string, RecipeLine[]> } = { items: {}, modifiers: {} }
  let rate = 25

  const itemSearch = { q: '' }  // the words in the item search survive redraws

  async function reload(notice = '') {
    try {
      let settings
      ;[menu, ings, recipes, settings] = await Promise.all([api.getMenu(m.store_id), api.listIngredients(m.store_id),
        api.listRecipes(m.store_id), api.getSettings(m.store_id)])
      rate = settings.tax_rate
    } catch (e) {
      mount('<div class="card"><h1>Problem</h1><div class="msg error"></div></div>')
      showMessage(document.querySelector('#office .msg'), (e as Error).message)
      return
    }
    if (!currentCat || !byId(menu.categories, currentCat)) currentCat = menu.categories[0]?.id ?? null
    overview(notice)
  }

  // ---------------- Overview ----------------
  function overview(notice = '') {
    const items = menu.items.filter((i) => i.category_id === currentCat)
    const groupNames = (itemId: string) =>
      menu.links.filter((l) => l.item_id === itemId).map((l) => byId(menu.groups, l.group_id)?.name).filter(Boolean).join(', ')
    const root = mount(`
      <div class="msg ${notice ? 'ok' : 'hidden'}">${esc(notice)}</div>
      <div class="menu-layout">
        <div class="card">
          <div class="top"><h2>Categories</h2><button class="secondary small" id="add-cat">+ Category</button></div>
          ${menu.categories.length ? '' : '<p class="hint">Start with a category, for example "Burgers".</p>'}
          <div class="cat-list">
            ${menu.categories.map((c) => `
              <div class="cat ${c.id === currentCat ? 'on' : ''} ${c.active ? '' : 'off'}" data-cat="${esc(c.id)}">
                <span>${esc(c.name)}${c.active ? '' : ' (hidden)'}</span>
                <button class="link" data-edit-cat="${esc(c.id)}">Edit</button>
              </div>`).join('')}
          </div>
        </div>
        <div class="card">
          ${currentCat ? `
          <div class="top">
            <h2>${esc(byId(menu.categories, currentCat)!.name)}</h2>
            <div class="row-btns">
              <button class="secondary small" id="add-item">+ Item</button>
              <button class="secondary small" id="add-meal">+ Meal deal</button>
            </div>
          </div>
          ${items.length > 1 ? listSearchBox('Search this category') : ''}
          ${items.length ? `<table>
            <thead><tr><th>Name</th><th>Price</th><th>Extras</th><th>Status</th><th></th></tr></thead>
            <tbody>${items.map((i) => `<tr>
              <td>${esc(i.name)}${i.kind === 'meal' ? ' <span class="badge meal">Meal deal</span>' : ''}</td>
              <td>${formatKr(i.price_ore)}</td>
              <td class="muted">${esc(groupNames(i.id)) || '—'}</td>
              <td><button class="badge-btn ${i.active ? 'on' : 'off'}" data-toggle="${esc(i.id)}"
                    title="Tap to switch">${i.active ? 'Available' : 'Sold out'}</button></td>
              <td style="text-align:right"><button class="link" data-edit-item="${esc(i.id)}">Edit</button></td>
            </tr>`).join('')}</tbody></table>${listSearchNone()}` : '<p class="hint">No items in this category yet.</p>'}
          ` : '<p class="hint">Add a category first.</p>'}
        </div>
      </div>
      <div class="space"></div>
      <div class="card">
        <div class="top">
          <div><h2>Extras</h2><p class="hint" style="margin:0">Groups of add-ons like "Burger extras: Cheese +5 kr, Bacon +10 kr, No onion".</p></div>
          <button class="secondary small" id="add-group">+ Extras group</button>
        </div>
        ${menu.groups.length ? `<table><tbody>${menu.groups.map((g) => `<tr>
            <td><b>${esc(g.name)}</b>${g.active ? '' : ' <span class="badge off">Off</span>'}</td>
            <td class="muted">${menu.extras.filter((e) => e.group_id === g.id && e.active)
              .map((e) => `${esc(e.name)}${e.price_ore ? ' +' + formatKr(e.price_ore) : ''}`).join(', ') || 'No extras'}</td>
            <td style="text-align:right"><button class="link" data-edit-group="${esc(g.id)}">Edit</button></td>
          </tr>`).join('')}</tbody></table>` : '<p class="hint">No extras groups yet.</p>'}
      </div>`)

    root.querySelectorAll<HTMLElement>('[data-cat]').forEach((el) =>
      el.addEventListener('click', (ev) => {
        if ((ev.target as HTMLElement).dataset.editCat) return
        currentCat = el.dataset.cat!
        overview()
      }))
    root.querySelector('#add-cat')!.addEventListener('click', () => categoryForm(null))
    root.querySelectorAll<HTMLButtonElement>('[data-edit-cat]').forEach((b) =>
      b.addEventListener('click', () => categoryForm(byId(menu.categories, b.dataset.editCat!)!)))
    root.querySelector('#add-item')?.addEventListener('click', () => itemForm(null, 'item'))
    root.querySelector('#add-meal')?.addEventListener('click', () => itemForm(null, 'meal'))
    root.querySelectorAll<HTMLButtonElement>('[data-edit-item]').forEach((b) =>
      b.addEventListener('click', () => { const it = byId(menu.items, b.dataset.editItem!)!; itemForm(it, it.kind) }))
    root.querySelector('#add-group')!.addEventListener('click', () => groupForm(null))
    root.querySelectorAll<HTMLButtonElement>('[data-edit-group]').forEach((b) =>
      b.addEventListener('click', () => groupForm(byId(menu.groups, b.dataset.editGroup!)!)))
    filterRows(root, 'tbody tr:has([data-toggle])', itemSearch)
    root.querySelectorAll<HTMLButtonElement>('[data-toggle]').forEach((b) =>
      b.addEventListener('click', async () => {
        const it = byId(menu.items, b.dataset.toggle!)!
        // The badge flips at once; if the server says no, it flips back and says why.
        const paint = (on: boolean) => {
          b.classList.toggle('on', on); b.classList.toggle('off', !on)
          b.textContent = on ? 'Available' : 'Sold out'
        }
        const to = !it.active
        b.disabled = true
        const ok = await instant(() => paint(to), () => paint(!to),
          () => api.setItemActive(m.store_id, it.id, to).then(() => true),
          (msg) => { b.disabled = false; showMessage(root.querySelector('.msg'), msg) })
        if (ok) await reload(`${it.name} is now ${to ? 'available' : 'sold out'}.`)
      }))
  }

  // ---------------- Button colour swatches ----------------
  function swatchRow(id: string, current: string | null | undefined, firstLabel: string): string {
    const cur = current ?? ''
    const sw = (key: string, name: string, style: string) =>
      `<button type="button" class="swatch ${key === cur ? 'on' : ''} ${key ? '' : 'auto'}" data-colour="${key}" title="${name}" aria-label="${name}" aria-pressed="${key === cur}" ${style}></button>`
    return `<label>Button colour on the till</label>
      <div class="swatches" id="${id}" role="group" aria-label="Button colour">
        ${sw('', firstLabel, '')}${COLOURS.map((c) => sw(c.key, c.name, `style="background:${c.hex}"`)).join('')}
      </div>`
  }
  function wireSwatches(form: HTMLElement, id: string) {
    const row = form.querySelector(`#${id}`)!
    row.querySelectorAll<HTMLButtonElement>('.swatch').forEach((b) => b.addEventListener('click', () => {
      row.querySelectorAll<HTMLButtonElement>('.swatch').forEach((x) => { x.classList.toggle('on', x === b); x.setAttribute('aria-pressed', String(x === b)) })
    }))
  }
  /** The picked colour, or undefined when it is the same as before (nothing to save). */
  function readSwatch(form: HTMLElement, id: string, before: string | null | undefined): string | null | undefined {
    const key = form.querySelector<HTMLElement>(`#${id} .swatch.on`)?.dataset.colour || null
    return key === (before ?? null) ? undefined : key
  }

  // ---------------- Category form ----------------
  function categoryForm(c: Category | null) {
    const root = mount(`
      <form class="card narrow" id="cat-form" novalidate>
        <h1>${c ? 'Edit category' : 'New category'}</h1>
        <label for="c-name">Name</label>
        <input id="c-name" maxlength="40" value="${esc(c?.name ?? '')}" placeholder="e.g. Burgers" />
        <label for="c-sort">Position (lower comes first)</label>
        <input id="c-sort" inputmode="numeric" value="${c?.sort ?? menu.categories.length + 1}" />
        ${swatchRow('c-colours', c?.colour, 'Automatic')}
        <label class="check"><input type="checkbox" id="c-active" ${c?.active === false ? '' : 'checked'} /> Show on the till</label>
        <button class="primary" type="submit">Save</button>
        <button class="link" type="button" id="cancel">Cancel</button>
        <div class="msg hidden" role="alert"></div>
      </form>`)
    const form = root.querySelector<HTMLFormElement>('#cat-form')!
    wireSwatches(form, 'c-colours')
    root.querySelector('#cancel')!.addEventListener('click', () => overview())
    form.addEventListener('submit', (ev) => {
      ev.preventDefault()
      const name = val(form, '#c-name')
      busy(submitBtn(form), form.querySelector('.msg'), async () => {
        if (!name.trim()) throw new Error('Please type a name.')
        const id = await api.saveCategory(m.store_id, {
          id: c?.id ?? null, name, sort: Number(val(form, '#c-sort')) || 0, active: checked(form, '#c-active'),
          colour: readSwatch(form, 'c-colours', c?.colour),
        })
        currentCat = id
        await reload(`Saved ${name.trim()}.`)
      })
    })
    form.querySelector<HTMLInputElement>('#c-name')!.focus()
  }

  // ---------------- Extras group form ----------------
  function groupForm(g: ExtrasGroup | null) {
    let rows: ExtraDraft[] = g
      ? menu.extras.filter((e) => e.group_id === g.id).map((e) => ({ id: e.id, name: e.name, price_ore: e.price_ore, active: e.active }))
      : [{ id: null, name: '', price_ore: 0, active: true }]
    const root = mount(`
      <form class="card narrow wide" id="group-form" novalidate>
        <h1>${g ? 'Edit extras' : 'New extras group'}</h1>
        <label for="g-name">Group name</label>
        <input id="g-name" maxlength="40" value="${esc(g?.name ?? '')}" placeholder="e.g. Burger extras" />
        <label for="g-max">How many can be picked? (empty = any number)</label>
        <input id="g-max" inputmode="numeric" value="${g?.max_select ?? ''}" />
        <label>Extras</label>
        <div id="rows"></div>
        <button class="link" type="button" id="add-row">+ Add an extra</button>
        <div id="x-recipe" class="recipe-panel hidden"></div>
        <label class="check"><input type="checkbox" id="g-active" ${g?.active === false ? '' : 'checked'} /> Group switched on</label>
        <button class="primary" type="submit">Save</button>
        <button class="link" type="button" id="cancel">Cancel</button>
        <div class="msg hidden" role="alert"></div>
      </form>`)
    const form = root.querySelector<HTMLFormElement>('#group-form')!
    const rowsEl = form.querySelector('#rows')!
    const readRows = () => {
      rowsEl.querySelectorAll<HTMLElement>('.extra-row').forEach((r, i) => {
        rows[i].name = r.querySelector<HTMLInputElement>('.x-name')!.value
        ;(rows[i] as any).priceText = r.querySelector<HTMLInputElement>('.x-price')!.value
        rows[i].active = r.querySelector<HTMLInputElement>('.x-active')!.checked
      })
    }
    const drawRows = () => {
      rowsEl.innerHTML = rows.map((r, i) => `
        <div class="extra-row">
          <input class="x-name" maxlength="40" placeholder="e.g. Cheese" value="${esc(r.name)}" aria-label="Extra ${i + 1} name" />
          <input class="x-price" inputmode="decimal" placeholder="0" value="${esc((r as any).priceText ?? krInput(r.price_ore))}" aria-label="Extra ${i + 1} price in kr" />
          <label class="check mini"><input type="checkbox" class="x-active" ${r.active ? 'checked' : ''} /> On</label>
          ${r.id ? `<button class="link" type="button" data-x-ing="${i}">Ingredients${recipes.modifiers[r.id]?.length ? ` (${recipes.modifiers[r.id].length})` : ''}</button>`
            : `<button class="link" type="button" data-remove="${i}">Remove</button>`}
        </div>`).join('')
      rowsEl.querySelectorAll<HTMLButtonElement>('[data-remove]').forEach((b) =>
        b.addEventListener('click', () => { readRows(); rows.splice(Number(b.dataset.remove), 1); drawRows() }))
      rowsEl.querySelectorAll<HTMLButtonElement>('[data-x-ing]').forEach((b) =>
        b.addEventListener('click', () => { readRows(); extraRecipe(rows[Number(b.dataset.xIng)]) }))
    }
    // What goes on the burger when this extra is picked (saved straight away, apart from the group's Save).
    const panel = form.querySelector<HTMLElement>('#x-recipe')!
    const extraRecipe = (x: ExtraDraft) => {
      panel.classList.remove('hidden')
      panel.innerHTML = `
        <h3>${esc(x.name)}: ingredients</h3>
        <p class="hint">What goes on when this extra is picked. Its cost is added to each sale.</p>
        <div class="x-editor"></div>
        <p class="cost-line" id="cost-line"></p>
        <div class="row-btns"><button class="secondary small" type="button" id="x-recipe-save">Save ingredients</button>
          <button class="link" type="button" id="x-recipe-close">Close</button></div>
        <div class="msg hidden" role="alert"></div>`
      const show = () => { panel.querySelector('#cost-line')!.textContent = ed.count() ? costLine(x.price_ore, rate, ed.cost()) : '' }
      const ed = recipeEditor(panel.querySelector<HTMLElement>('.x-editor')!, recipes.modifiers[x.id!] ?? [], ings, show)
      show()
      panel.querySelector('#x-recipe-close')!.addEventListener('click', () => panel.classList.add('hidden'))
      const save = panel.querySelector<HTMLButtonElement>('#x-recipe-save')!
      save.addEventListener('click', () => busy(save, panel.querySelector('.msg'), async () => {
        const lines = ed.read()
        await api.setModifierRecipe(m.store_id, x.id!, lines)
        recipes.modifiers[x.id!] = lines
        showMessage(panel.querySelector('.msg'), `Saved the ingredients of ${x.name}.`, 'ok')
      }))
      panel.scrollIntoView({ block: 'nearest' })
    }
    drawRows()
    form.querySelector('#add-row')!.addEventListener('click', () => {
      readRows(); rows.push({ id: null, name: '', price_ore: 0, active: true }); drawRows()
      rowsEl.querySelector<HTMLInputElement>('.extra-row:last-child .x-name')?.focus()
    })
    root.querySelector('#cancel')!.addEventListener('click', () => overview())
    form.addEventListener('submit', (ev) => {
      ev.preventDefault()
      readRows()
      const name = val(form, '#g-name')
      busy(submitBtn(form), form.querySelector('.msg'), async () => {
        if (!name.trim()) throw new Error('Please type a group name.')
        const maxText = val(form, '#g-max').trim()
        const max = maxText === '' ? null : Number(maxText)
        if (max !== null && !(Number.isInteger(max) && max >= 1)) throw new Error('"How many" must be empty or a whole number from 1.')
        const keep = rows.filter((r) => r.id || r.name.trim())
        for (const r of keep) {
          if (!r.name.trim()) throw new Error('Every extra needs a name.')
          const t = String((r as any).priceText ?? krInput(r.price_ore)).trim()
          const p = t === '' ? 0 : parseKr(t)
          if (p === null) throw new Error(`The price for "${r.name.trim()}" isn't a valid amount. Use for example 5 or 5,50.`)
          r.price_ore = p
        }
        await api.saveExtrasGroup(m.store_id, { id: g?.id ?? null, name, max_select: max, active: checked(form, '#g-active'), extras: keep })
        await reload(`Saved ${name.trim()}.`)
      })
    })
  }

  // ---------------- Item / meal deal form ----------------
  function itemForm(item: MenuItem | null, kind: 'item' | 'meal') {
    const normalItems = menu.items.filter((i) => i.kind === 'item')
    let steps: ItemDraft['slots'] = item && kind === 'meal'
      ? menu.slots.filter((s) => s.meal_item_id === item.id).map((s) => ({
          name: s.name,
          options: menu.options.filter((o) => o.slot_id === s.id).map((o) => ({ item_id: o.item_id, price_ore: o.price_ore })),
        }))
      : kind === 'meal' ? [{ name: 'Burger', options: [] }, { name: 'Side', options: [] }, { name: 'Drink', options: [] }] : []
    const linked = new Set(item ? menu.links.filter((l) => l.item_id === item.id).map((l) => l.group_id) : [])
    const isMeal = kind === 'meal'

    const root = mount(`
      <form class="card narrow wide" id="item-form" novalidate>
        <h1>${item ? 'Edit ' + esc(item.name) : isMeal ? 'New meal deal' : 'New item'}</h1>
        <label for="i-name">Name</label>
        <input id="i-name" maxlength="60" value="${esc(item?.name ?? '')}" placeholder="${isMeal ? 'e.g. Burger Meal' : 'e.g. Classic Burger'}" />
        <div class="row">
          <div><label for="i-price">${isMeal ? 'Meal price (kr, incl. moms)' : 'Price (kr, incl. moms)'}</label>
            <input id="i-price" inputmode="decimal" value="${item ? krInput(item.price_ore) : ''}" placeholder="e.g. 65 or 65,50" /></div>
          <div><label for="i-cat">Category</label>
            <select id="i-cat">${menu.categories.map((c) =>
              `<option value="${esc(c.id)}" ${c.id === (item?.category_id ?? currentCat) ? 'selected' : ''}>${esc(c.name)}</option>`).join('')}</select></div>
        </div>
        <label for="i-sort">Position (lower comes first)</label>
        <input id="i-sort" inputmode="numeric" value="${item?.sort ?? menu.items.filter((i) => i.category_id === currentCat).length + 1}" />
        ${!isMeal ? `
        <label>Recipe with amounts (for food cost; the names are shown to guests and the kitchen)</label>
        <div id="recipe" class="recipe-box"></div>
        <p class="cost-line" id="cost-line"></p>
        <div id="free-recipe">
          <label for="i-ingredients">Recipe (one ingredient per line, shown to guests and the kitchen)</label>
          <textarea id="i-ingredients" maxlength="300" rows="5" placeholder="Smashed buff patty&#10;Cheddar&#10;Pickles&#10;Onion&#10;Buff sauce">${esc(item?.ingredients ?? '')}</textarea>
        </div>
        <label>Extras offered with this item</label>
        ${menu.groups.length ? menu.groups.map((g) => `
          <label class="check"><input type="checkbox" class="i-group" value="${esc(g.id)}" ${linked.has(g.id) ? 'checked' : ''} /> ${esc(g.name)}</label>`).join('')
          : '<p class="hint">No extras groups yet. You can add them under Extras on the Menu tab.</p>'}` : `
        <label>Choice steps</label>
        <p class="hint">Staff go through these steps in order. Tick what can be chosen at each step, and add a surcharge if needed (e.g. large fries +5).</p>
        <div id="steps"></div>
        <button class="link" type="button" id="add-step">+ Add a step</button>`}
        ${swatchRow('i-colours', item?.colour, 'Same as category')}
        <label class="check"><input type="checkbox" id="i-active" ${item?.active === false ? '' : 'checked'} /> Available (untick for sold out)</label>
        <button class="primary" type="submit">Save</button>
        <button class="link" type="button" id="cancel">Cancel</button>
        <div class="msg hidden" role="alert"></div>
      </form>`)
    const form = root.querySelector<HTMLFormElement>('#item-form')!
    wireSwatches(form, 'i-colours')
    const stepsEl = form.querySelector('#steps')
    const recipeEl = form.querySelector<HTMLElement>('#recipe')
    const showCost = () => {
      if (!recipeEl) return
      const price = parseKr(val(form, '#i-price'))
      form.querySelector('#cost-line')!.textContent = editor!.count() && price !== null ? costLine(price, rate, editor!.cost()) : ''
      form.querySelector('#free-recipe')!.classList.toggle('hidden', editor!.count() > 0)
    }
    const editor = recipeEl ? recipeEditor(recipeEl, item ? recipes.items[item.id] ?? [] : [], ings, showCost) : null
    form.querySelector('#i-price')!.addEventListener('input', showCost)
    showCost()

    const readSteps = () => {
      stepsEl?.querySelectorAll<HTMLElement>('.step').forEach((el, i) => {
        steps[i].name = el.querySelector<HTMLInputElement>('.s-name')!.value
        steps[i].options = [...el.querySelectorAll<HTMLElement>('.opt')]
          .filter((o) => o.querySelector<HTMLInputElement>('.o-on')!.checked)
          .map((o) => ({ item_id: o.dataset.item!, price_ore: -1, text: o.querySelector<HTMLInputElement>('.o-price')!.value } as any))
      })
    }
    const drawSteps = () => {
      if (!stepsEl) return
      stepsEl.innerHTML = steps.map((s, i) => `
        <div class="step">
          <div class="step-head">
            <b>Step ${i + 1}</b>
            <input class="s-name" maxlength="40" value="${esc(s.name)}" placeholder="e.g. Drink" aria-label="Step ${i + 1} name" />
            <button class="link" type="button" data-del-step="${i}">Remove step</button>
          </div>
          ${normalItems.length ? menu.categories.filter((c) => normalItems.some((it) => it.category_id === c.id)).map((c) =>
            `<div class="opt-cat">${esc(c.name)}</div>` + normalItems.filter((it) => it.category_id === c.id).map((it) => {
            const o = s.options.find((x) => x.item_id === it.id) as any
            const price = o ? (o.text ?? (o.price_ore ? krInput(o.price_ore) : '')) : ''
            return `<div class="opt" data-item="${esc(it.id)}">
              <label class="check mini"><input type="checkbox" class="o-on" ${o ? 'checked' : ''} /> ${esc(it.name)}</label>
              <span class="muted">surcharge</span>
              <input class="o-price" inputmode="decimal" placeholder="0" value="${esc(price)}" aria-label="${esc(it.name)} surcharge in kr" />
            </div>`
          }).join('')).join('') : '<p class="hint">Add normal items (burgers, sides, drinks) first, then build the meal from them.</p>'}
        </div>`).join('')
      stepsEl.querySelectorAll<HTMLButtonElement>('[data-del-step]').forEach((b) =>
        b.addEventListener('click', () => { readSteps(); steps.splice(Number(b.dataset.delStep), 1); drawSteps() }))
    }
    drawSteps()
    form.querySelector('#add-step')?.addEventListener('click', () => { readSteps(); steps.push({ name: '', options: [] }); drawSteps() })
    root.querySelector('#cancel')!.addEventListener('click', () => overview())

    form.addEventListener('submit', (ev) => {
      ev.preventDefault()
      readSteps()
      const name = val(form, '#i-name')
      busy(submitBtn(form), form.querySelector('.msg'), async () => {
        if (!name.trim()) throw new Error('Please type a name.')
        const price = parseKr(val(form, '#i-price'))
        if (price === null) throw new Error('Please type a valid price, for example 65 or 65,50.')
        const slots = steps.map((s, i) => {
          if (!s.name.trim()) throw new Error(`Step ${i + 1} needs a name, for example "Drink".`)
          if (!s.options.length) throw new Error(`Tick at least one option in step ${i + 1} (${s.name.trim()}).`)
          return {
            name: s.name,
            options: s.options.map((o: any) => {
              const p = o.text === undefined ? o.price_ore : o.text.trim() === '' ? 0 : parseKr(o.text)
              if (p === null) throw new Error(`A surcharge in step ${i + 1} isn't a valid amount.`)
              return { item_id: o.item_id, price_ore: p }
            }),
          }
        })
        if (isMeal && !slots.length) throw new Error('A meal deal needs at least one step.')
        const recipe = editor ? editor.read() : undefined
        const catId = (form.querySelector('#i-cat') as HTMLSelectElement).value
        await api.saveItem(m.store_id, {
          id: item?.id ?? null, category_id: catId, name, kind, price_ore: price,
          active: checked(form, '#i-active'), sort: Number(val(form, '#i-sort')) || 0,
          group_ids: [...form.querySelectorAll<HTMLInputElement>('.i-group:checked')].map((c) => c.value),
          slots, colour: readSwatch(form, 'i-colours', item?.colour),
          ...(isMeal ? {} : { ingredients: val(form, '#i-ingredients'), recipe }),
        })
        currentCat = catId
        await reload(`Saved ${name.trim()}.`)
      })
    })
    form.querySelector<HTMLInputElement>('#i-name')!.focus()
  }

  await reload()
}

function val(form: HTMLElement, sel: string) { return form.querySelector<HTMLInputElement>(sel)!.value }
function checked(form: HTMLElement, sel: string) { return form.querySelector<HTMLInputElement>(sel)!.checked }
function submitBtn(form: HTMLElement) { return form.querySelector<HTMLButtonElement>('button[type=submit]')! }
