import type { TestBody } from 'claude-code/testing'

type On = Parameters<TestBody>[1]

/** The plugin's state, kept in memory as the engine keeps it: what a test seeds, then every write. */
export function memoryState(on: On, initial: Record<string, unknown>) {
  const values = new Map<string, { value: unknown; version: number }>(
    Object.entries(initial).map(([key, value]) => [key, { value, version: 1 }]),
  )
  on('state.get', (_, e) => {
    const at = values.get((e as { key: string }).key)
    return { value: at === undefined ? { value: undefined, version: 0 } : at }
  })
  on('state.set', (_, e) => {
    const { key, value, ifVersion } = e as { key: string; value: unknown; ifVersion?: number }
    const version = values.get(key)?.version ?? 0
    if (ifVersion !== undefined && ifVersion !== version) return { value: { isSet: false, version } }
    values.set(key, { value, version: version + 1 })
    return { value: { isSet: true, version: version + 1 } }
  })
  return {
    get: (key: string) => values.get(key)?.value,
    /** A write from outside the plugin's hooks, such as a press in the band. */
    set: (key: string, value: unknown) => values.set(key, { value, version: (values.get(key)?.version ?? 0) + 1 }),
  }
}
