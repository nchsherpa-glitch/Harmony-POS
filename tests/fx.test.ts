import { afterEach, describe, expect, it, vi } from 'vitest'
import { cheatProgress, debounce, instant, latestOnly, matches, skeleton, STALE } from '../src/fx'

describe('cheating bar', () => {
  it('starts at nothing, keeps moving, never passes 90 %', () => {
    expect(cheatProgress(0, 1500)).toBe(0)
    const xs = [0, 100, 1000, 10000, 1e6].map((t) => cheatProgress(t, 1500))
    for (let i = 1; i < xs.length; i++) expect(xs[i]).toBeGreaterThan(xs[i - 1])
    expect(xs.every((x) => x < 0.9)).toBe(true)
    expect(cheatProgress(1500, 1500)).toBeCloseTo(0.569, 2)
  })
})

describe('instant taps', () => {
  it('shows the change before the database answers', async () => {
    const seen: string[] = []
    let finish!: () => void
    const p = instant(() => seen.push('apply'), () => seen.push('revert'),
      () => new Promise<void>((r) => { finish = r }), (m) => seen.push('error ' + m))
    expect(seen).toEqual(['apply'])
    finish(); await p
    expect(seen).toEqual(['apply'])
  })
  it('flips back and says why when the database says no', async () => {
    const seen: string[] = []
    const out = await instant(() => seen.push('apply'), () => seen.push('revert'),
      () => Promise.reject(new Error('nope')), (m) => seen.push('error ' + m))
    expect(out).toBeUndefined()
    expect(seen).toEqual(['apply', 'revert', 'error nope'])
  })
})

describe('search timing', () => {
  afterEach(() => { vi.useRealTimers() })
  it('waits for a pause in typing, then runs once with the last text', () => {
    vi.useFakeTimers()
    const fn = vi.fn()
    const d = debounce(fn, 300)
    d('1'); vi.advanceTimersByTime(100); d('12'); vi.advanceTimersByTime(100); d('123')
    expect(fn).not.toHaveBeenCalled()
    vi.advanceTimersByTime(300)
    expect(fn).toHaveBeenCalledTimes(1)
    expect(fn).toHaveBeenCalledWith('123')
  })
  it('ignores an older answer that arrives late', async () => {
    const waits: Record<string, (v: string) => void> = {}
    const search = latestOnly((q: string) => new Promise<string>((r) => { waits[q] = r }))
    const first = search('1'), second = search('12')
    waits['12']('result 12'); waits['1']('result 1')
    expect(await second).toBe('result 12')
    expect(await first).toBe(STALE)
  })
  it('matches without caring about capitals or accents', () => {
    expect(matches('Æble kage', 'æb')).toBe(true)
    expect(matches('Café Latte', 'cafe')).toBe(true)
    expect(matches('Classic Burger', 'CHE')).toBe(false)
    expect(matches('Cheeseburger', 'che')).toBe(true)
    expect(matches('Anything', '  ')).toBe(true)
  })
})

describe('skeleton screens', () => {
  it('draws shapes of what is coming, marked as loading', () => {
    const html = skeleton('table', 3)
    expect(html).toContain('aria-busy="true"')
    expect(html.match(/class="skel-row"/g)).toHaveLength(3)
    expect(html).not.toMatch(/Loading…/)
    expect(skeleton('tiles', 6).match(/class="skel skel-tile"/g)).toHaveLength(6)
  })
})
