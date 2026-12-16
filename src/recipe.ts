/** A menu item's recipe as a list. Same rule as private.recipe_list in the database: split on new lines and commas, trim,
 *  drop empty pieces, keep the first spelling of a repeat (any case), in the order written. */
export function recipeList(text: string | null | undefined): string[] {
  const seen = new Set<string>(), out: string[] = []
  for (const piece of (text ?? '').split(/[\n\r,]+/)) {
    const w = piece.trim()
    if (w && !seen.has(w.toLowerCase())) { seen.add(w.toLowerCase()); out.push(w) }
  }
  return out
}
