import { expect, mock, test } from 'claude-code/testing'
import { memoryState } from './state'
import type { TestBody } from 'claude-code/testing'

type Engine = Parameters<TestBody>[0]
type On = Parameters<TestBody>[1]

const NOW = 1_000_000

test('a build running when the plugin reloads is read on from its output, to its end', async ($, on) => {
  const clock = mock.clock(on, { now: NOW })
  mock.store(on)
  let log = '> Task :app:compileDebugKotlin\n'
  on('fs.stat', () => ({ value: { kind: 'file', size: log.length, mtimeMs: NOW, isLink: false } }))
  on('fs.read', (_, e) => {
    const path = (e as { path: string }).path
    if (!path.endsWith('.output')) throw new Error('not found')
    return { value: log }
  })
  on('fs.exists', () => ({ value: false }))
  on('process.run', () => ({ value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }))
  on('session.cwd', () => ({ value: '/nowhere' }))
  on('session.id', () => ({ value: 'test-session' }))
  on('session.start', (_, e) => ({ cwd: (e as { cwd: string }).cwd }))

  // What the plugin stored before the reload: a build under way, and where its output goes.
  const state = memoryState(on, {
    build: {
      platform: 'Android', target: '', phase: 'Compiling', status: 'running', startedAt: NOW - 23_000,
      now: NOW, endedAt: null, estimateMs: 180_000, error: null, explained: null, logPath: '/tmp/b.output', port: null,
    },
  })
  await $.session.start({ cwd: '/nowhere', surface: 'terminal', isInteractive: true })

  log += '> Task :app:installDebug\nBUILD SUCCESSFUL in 2m\n[exited with code 0]\n'
  await clock.advance(1500)
  // The single build of the version before moved into the per-platform list, and was read to its end.
  expect(state.get('build') ?? null).toBeNull()
  expect((state.get('builds') as Record<string, { status: string }>).Android?.status).toBe('done')
})

test('a build picked up after a reload keeps only its time: what it showed was not watched as it came', async ($, on) => {
  const clock = mock.clock(on, { now: NOW })
  const store = new Map<string, unknown>()
  on('store.get', (_, e) => ({ value: store.get((e as { key: string }).key) }))
  on('store.set', (_, e) => {
    store.set((e as { key: string }).key, (e as { value: unknown }).value)
    return { value: undefined }
  })
  let log = '> Task :app:compileDebugKotlin\n'
  on('fs.stat', () => ({ value: { kind: 'file', size: log.length, mtimeMs: NOW, isLink: false } }))
  on('fs.read', (_, e) => {
    if (!(e as { path: string }).path.endsWith('.output')) throw new Error('not found')
    return { value: log }
  })
  on('fs.exists', () => ({ value: false }))
  on('process.run', () => ({ value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }))
  on('session.cwd', () => ({ value: '/nowhere' }))
  on('session.id', () => ({ value: 'test-session' }))
  on('session.start', (_, e) => ({ cwd: (e as { cwd: string }).cwd }))
  memoryState(on, {
    builds: {
      Android: {
        platform: 'Android', target: '', phase: 'Compiling', status: 'running', startedAt: NOW - 23_000, now: NOW,
        endedAt: null, estimateMs: 180_000, error: null, explained: null, logPath: '/tmp/b.output', port: null,
        cold: false, tasksSeen: 1, builtAt: null, progress: 0.1, fromStart: true,
      },
    },
  })
  await $.session.start({ cwd: '/nowhere', surface: 'terminal', isInteractive: true })
  log += '> Task :app:installDebug\nBUILD SUCCESSFUL in 2m\n[exited with code 0]\n'
  await clock.advance(1500)
  expect(store.get('durations:v3:/nowhere:Android:run:device')).toEqual([{ ms: 24_000, cold: false }])
})

test('a build refused before it ran leaves no failed build behind', async ($, on) => {
  const clock = mock.clock(on, { now: NOW })
  mock.store(on)
  on('fs.exists', () => ({ value: false }))
  on('process.run', () => ({ value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }))
  on('session.cwd', () => ({ value: '/nowhere' }))
  on('session.id', () => ({ value: 'test-session' }))
  const state = memoryState(on, {})
  // Beneath the plugin: the call errors with no output, as when a permission check stops it.
  let seen: unknown = 'never'
  on('tool.call', () => {
    seen = (state.get('builds') as Record<string, unknown> | undefined)?.iOS ?? null
    return { isError: true, result: 'The call was not reviewed.' }
  })
  await $.tool.call({ tool: 'Bash', command: 'npx react-native run-ios --device "Test iPhone"', description: 'Build' })
  // The plugin took it for a build while it ran, and dropped it once it was refused.
  expect((seen as { target?: string } | null)?.target).toBe('Test iPhone')
  expect(state.get('builds')).toEqual({})
  // Let the phone polling the call started settle before the test ends.
  await clock.advance(0)
})

test('an Android build started while an iOS one runs leaves both running, each read to its own end', async ($, on) => {
  const clock = mock.clock(on, { now: NOW })
  mock.store(on)
  const logs: Record<string, string> = { '/tmp/ios.output': 'info Building\n', '/tmp/android.output': '> Task :app:compileDebugKotlin\n' }
  on('fs.stat', (_, e) => ({ value: { kind: 'file', size: (logs[(e as { path: string }).path] ?? '').length, mtimeMs: NOW, isLink: false } }))
  on('fs.read', (_, e) => {
    const text = logs[(e as { path: string }).path]
    if (text === undefined) throw new Error('not found')
    return { value: text }
  })
  on('fs.exists', () => ({ value: false }))
  on('process.run', () => ({ value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }))
  on('session.cwd', () => ({ value: '/nowhere' }))
  on('session.id', () => ({ value: 'test-session' }))
  const state = memoryState(on, {})
  on('tool.call', (_, e) => {
    const isIos = (e as { command: string }).command.includes('ios')
    return { result: { stdout: '', stderr: '', backgroundOutputPath: isIos ? '/tmp/ios.output' : '/tmp/android.output' } }
  })
  await $.tool.call({ tool: 'Bash', command: 'npx react-native run-ios --device "Test iPhone"', description: 'iOS', run_in_background: true })
  await $.tool.call({ tool: 'Bash', command: '(cd android && ./gradlew :app:assembleDebug)', description: 'Android', run_in_background: true })
  const builds = () => state.get('builds') as Record<string, { status: string }>
  expect(Object.keys(builds()).sort()).toEqual(['Android', 'iOS'])

  logs['/tmp/android.output'] += 'BUILD SUCCESSFUL in 1m\n[exited with code 0]\n'
  await clock.advance(1500)
  expect(builds().Android?.status).toBe('done')
  expect(builds().iOS?.status).toBe('running')

  logs['/tmp/ios.output'] += 'success Successfully launched the app\n[exited with code 0]\n'
  await clock.advance(1500)
  expect(builds().iOS?.status).toBe('done')
})

/** A background iOS build under way, with its output in `logs`, and how often that output is looked at. */
async function watchedBuild($: Engine, on: On) {
  const clock = mock.clock(on, { now: NOW })
  mock.store(on)
  const logs: Record<string, string> = { '/tmp/ios.output': 'info Building\n' }
  let stats = 0
  on('fs.stat', (_, e) => {
    stats++
    return { value: { kind: 'file', size: (logs[(e as { path: string }).path] ?? '').length, mtimeMs: NOW, isLink: false } }
  })
  on('fs.read', (_, e) => {
    const text = logs[(e as { path: string }).path]
    if (text === undefined) throw new Error('not found')
    return { value: text }
  })
  on('fs.exists', () => ({ value: false }))
  on('process.run', () => ({ value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }))
  on('session.cwd', () => ({ value: '/nowhere' }))
  on('session.id', () => ({ value: 'test-session' }))
  const state = memoryState(on, {})
  on('tool.call', () => ({ result: { stdout: '', stderr: '', backgroundOutputPath: '/tmp/ios.output' } }))
  await $.tool.call({ tool: 'Bash', command: 'npx react-native run-ios --device "Test iPhone"', description: 'iOS', run_in_background: true })
  const builds = () => state.get('builds') as Record<string, { status: string }>
  return { clock, logs, state, builds, stats: () => stats }
}

test('a dismissed build is no longer read: its output is not looked at again', async ($, on) => {
  const { clock, state, stats } = await watchedBuild($, on)
  await clock.advance(3000)
  expect(stats()).toBeGreaterThan(0)
  // Dismiss, as the band's button and Niche's request do it: the row goes.
  state.set('builds', {})
  await clock.advance(1500)
  const after = stats()
  await clock.advance(60_000)
  expect(stats()).toBe(after)
  expect(state.get('builds')).toEqual({})
})

test('a build that has finished is read no more, and its row stays until dismissed', async ($, on) => {
  const { clock, logs, builds, stats } = await watchedBuild($, on)
  logs['/tmp/ios.output'] += 'success Successfully launched the app\n[exited with code 0]\n'
  await clock.advance(1500)
  expect(builds().iOS?.status).toBe('done')
  const after = stats()
  await clock.advance(10 * 60_000)
  expect(stats()).toBe(after)
  expect(builds().iOS?.status).toBe('done')
})

test('a build gone quiet is read every five seconds, not every second, and still read to its end', async ($, on) => {
  const { clock, logs, builds, stats } = await watchedBuild($, on)
  // Nothing printed for five minutes: killed without an exit line, or Xcode compiling.
  await clock.advance(5 * 60_000 + 1000)
  const quiet = stats()
  await clock.advance(60_000)
  expect(stats() - quiet).toBeGreaterThanOrEqual(10)
  expect(stats() - quiet).toBeLessThanOrEqual(13)
  // It prints again: back to every second.
  logs['/tmp/ios.output'] += 'info Installing the app\n'
  await clock.advance(6000)
  const printing = stats()
  await clock.advance(10_000)
  expect(stats() - printing).toBeGreaterThanOrEqual(9)
  logs['/tmp/ios.output'] += 'success Successfully launched the app\n[exited with code 0]\n'
  await clock.advance(1500)
  expect(builds().iOS?.status).toBe('done')
})

test("a finished build's time is the next one's estimate, in the same folder, a guess until there are two", async ($, on) => {
  const clock = mock.clock(on, { now: NOW })
  mock.store(on)
  on('fs.exists', () => ({ value: false }))
  on('process.run', () => ({ value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }))
  on('session.cwd', () => ({ value: '/nowhere' }))
  on('session.id', () => ({ value: 'test-session' }))
  const state = memoryState(on, {})
  const seen: Array<{ estimateMs: number; estimateIsGuess?: boolean }> = []
  on('tool.call', async () => {
    seen.push((state.get('builds') as Record<string, { estimateMs: number; estimateIsGuess?: boolean }>).iOS!)
    await clock.advance(90_000)
    return { result: { stdout: 'info Building\nsuccess Successfully built the app\n', stderr: '', interrupted: false } }
  })
  const build = { tool: 'Bash', command: 'npx react-native run-ios --device "Test iPhone"', description: 'Build' } as const
  await $.tool.call(build)
  await $.tool.call(build)
  await $.tool.call(build)
  expect(seen[0]).toMatchObject({ estimateMs: 4 * 60_000, estimateIsGuess: true })
  expect(seen[1]).toMatchObject({ estimateMs: 90_000, estimateIsGuess: true })
  expect(seen[2]).toMatchObject({ estimateMs: 90_000, estimateIsGuess: false })
  expect((state.get('builds') as Record<string, { outcome?: string }>).iOS?.outcome).toBe('installed')
  await clock.advance(0)
})

test('a build is kept by its place, with what its start check saw, and the other place borrows it as a guess', async ($, on) => {
  const clock = mock.clock(on, { now: NOW })
  const store = new Map<string, unknown>()
  on('store.get', (_, e) => ({ value: store.get((e as { key: string }).key) }))
  on('store.set', (_, e) => {
    store.set((e as { key: string }).key, (e as { value: unknown }).value)
    return { value: undefined }
  })
  on('fs.exists', () => ({ value: false }))
  const checks: string[][] = []
  on('process.run', (_, e) => {
    const argv = (e as { argv: string[] }).argv
    // The start check: the Simulator's products are missing, a phone's are there.
    if (argv[0] === 'sh' && argv[2]?.includes('DerivedData')) {
      checks.push(argv.slice(4))
      return { value: { exitCode: 0, stdout: argv[7] === 'iphonesimulator' ? 'cold\n' : 'warm\n', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
    }
    return { value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })
  on('session.cwd', () => ({ value: '/nowhere' }))
  on('session.id', () => ({ value: 'test-session' }))
  const state = memoryState(on, {})
  const seen: Array<{ estimateMs: number; estimateIsGuess?: boolean; cold?: boolean | null }> = []
  on('tool.call', async () => {
    seen.push((state.get('builds') as Record<string, { estimateMs: number; estimateIsGuess?: boolean; cold?: boolean | null }>).iOS!)
    await clock.advance(100_000)
    return { result: { stdout: 'info Building\nsuccess Successfully built the app\n', stderr: '', interrupted: false } }
  })
  await $.tool.call({ tool: 'Bash', command: 'npx react-native run-ios --simulator "iPhone 17"', description: 'Build' })
  expect(checks[0]).toEqual(['/nowhere', 'iOS', 'Debug', 'iphonesimulator'])
  expect(seen[0]).toMatchObject({ cold: true, estimateIsGuess: true })
  expect(store.get('durations:v3:/nowhere:iOS:run:simulator')).toEqual([{ ms: 100_000, cold: true }])
  expect(store.get('durations:v3:/nowhere:iOS:run:device')).toBeUndefined()
  // A phone has no history of its own yet: the Simulator's, as a guess.
  await $.tool.call({ tool: 'Bash', command: 'npx react-native run-ios --device "Test iPhone"', description: 'Build' })
  expect(checks[1]).toEqual(['/nowhere', 'iOS', 'Debug', 'iphoneos'])
  expect(seen[1]).toMatchObject({ cold: false, estimateMs: 100_000, estimateIsGuess: true })
  expect(store.get('durations:v3:/nowhere:iOS:run:device')).toEqual([{ ms: 100_000, cold: false }])
  await clock.advance(0)
})

test('a watched Gradle build moves its ring by its task lines, keeps its estimate until built, and is kept whole', async ($, on) => {
  const clock = mock.clock(on, { now: NOW })
  const store = new Map<string, unknown>([
    ['durations:v3:/nowhere:Android:run:device', [
      { ms: 60_000, builtMs: 50_000, cold: false, tasks: 10 },
      { ms: 62_000, builtMs: 52_000, cold: false, tasks: 10 },
    ]],
  ])
  on('store.get', (_, e) => ({ value: store.get((e as { key: string }).key) }))
  on('store.set', (_, e) => {
    store.set((e as { key: string }).key, (e as { value: unknown }).value)
    return { value: undefined }
  })
  const logs: Record<string, string> = { '/tmp/a.output': 'info Building\n' }
  on('fs.stat', (_, e) => ({ value: { kind: 'file', size: (logs[(e as { path: string }).path] ?? '').length, mtimeMs: NOW, isLink: false } }))
  on('fs.read', (_, e) => {
    const text = logs[(e as { path: string }).path]
    if (text === undefined) throw new Error('not found')
    return { value: text }
  })
  on('fs.exists', () => ({ value: false }))
  on('process.run', (_, e) => {
    const argv = (e as { argv: string[] }).argv
    const stdout = argv[0] === 'sh' && argv[2]?.includes('outputs/apk') ? 'warm\n' : ''
    return { value: { exitCode: 0, stdout, stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })
  on('session.cwd', () => ({ value: '/nowhere' }))
  on('session.id', () => ({ value: 'test-session' }))
  const state = memoryState(on, {})
  on('tool.call', () => ({ result: { stdout: '', stderr: '', backgroundOutputPath: '/tmp/a.output' } }))
  await $.tool.call({ tool: 'Bash', command: 'npx react-native run-android', description: 'Android', run_in_background: true })
  type B = { estimateMs: number; estimateIsGuess?: boolean; progress?: number; status: string; cold?: boolean | null }
  const build = () => (state.get('builds') as Record<string, B>).Android!
  expect(build()).toMatchObject({ estimateMs: 61_000, estimateIsGuess: false, cold: false })
  const rings: number[] = []
  for (let i = 0; i < 5; i++) {
    logs['/tmp/a.output'] += `> Task :app:step${i}\n`
    await clock.advance(6_000)
    rings.push(build().progress ?? -1)
  }
  // Half its tasks at 30 s: about half way, by its task lines, and its estimate as it was.
  expect(rings.every((r, i) => i === 0 || r >= rings[i - 1]!)).toBe(true)
  expect(rings[4]!).toBeGreaterThan(0.4)
  expect(build().estimateMs).toBe(61_000)
  // Its task lines stop coming (a hung build): the estimate stays, so it can be called long and dismissed, and the
  // ring waits at 95%.
  await clock.advance(120_000)
  expect(build()).toMatchObject({ estimateMs: 61_000, estimateIsGuess: false, progress: 0.95 })
  logs['/tmp/a.output'] += '> Task :app:installDebug\nBUILD SUCCESSFUL in 3m\n'
  await clock.advance(2_000)
  // Built: its time to then and this place's own tail of ten seconds.
  const builtAt = (build() as { builtAt?: number }).builtAt!
  expect(build().estimateMs).toBe(builtAt - (NOW + 0) + 10_000)
  logs['/tmp/a.output'] += 'info Starting the app\n[exited with code 0]\n'
  await clock.advance(2_000)
  expect(build().status).toBe('done')
  const kept = store.get('durations:v3:/nowhere:Android:run:device') as Array<{ ms: number; builtMs?: number; tasks?: number; cold?: boolean }>
  expect(kept).toHaveLength(3)
  expect(kept[2]).toMatchObject({ cold: false, tasks: 6 })
  expect(kept[2]!.builtMs! > 0 && kept[2]!.builtMs! <= kept[2]!.ms).toBe(true)
})

test('a build a locked phone would not open is installed, not opened, and nothing opens it while locked', async ($, on) => {
  const clock = mock.clock(on, { now: NOW })
  mock.store(on)
  on('fs.exists', () => ({ value: false }))
  const ran: string[] = []
  on('process.run', (_, e) => {
    const argv = (e as { argv: string[] }).argv
    ran.push(argv.join(' '))
    // The phone stays in reach while the plugin polls.
    const stdout = argv.join(' ') === 'xcrun devicectl list devices'
      ? 'Name          Hostname   Identifier                                    State         Model                    Reality\n' +
        'Test iPhone              00008120-000A00000000001E (UDID)              connected     iPhone 15 (iPhone15,4)   physical\n'
      : ''
    return { value: { exitCode: 0, stdout, stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })
  const toasts: string[] = []
  on('ui.toast', (_, e) => {
    toasts.push((e as { text?: string; message?: string }).text ?? (e as { message?: string }).message ?? JSON.stringify(e))
    return { value: undefined }
  })
  on('session.cwd', () => ({ value: '/nowhere' }))
  on('session.id', () => ({ value: 'test-session' }))
  // The phone and this branch's server known, so an install would connect it straight after.
  const state = memoryState(on, {
    devices: {
      list: [{ name: 'Test iPhone', kind: 'iPhone', udid: 'u1', link: 'cable', isLive: false, port: null }],
      servers: [{ port: 8081, branch: 'main', isMine: true }],
      macName: 'example-mac.local',
      myBranch: 'main',
      checkedAt: NOW,
    },
  })
  on('tool.call', async () => {
    await clock.advance(90_000)
    return {
      result: {
        stdout:
          'success Successfully built the app\nsuccess Installed the app on the device.\ninfo Launching "notesApp"\n' +
          'error Failed to launch the app on simulator, ERROR: The application failed to launch.\n' +
          '  NSLocalizedFailureReason = The request was denied by service delegate (SBMainWorkspace) for reason: Locked\n',
        stderr: '',
        interrupted: false,
      },
    }
  })
  await $.tool.call({ tool: 'Bash', command: 'npx react-native run-ios --device "Test iPhone" --port 8081', description: 'Build' } as const)
  const ios = (state.get('builds') as Record<string, { status?: string; outcome?: string }>).iOS
  expect(ios?.status).toBe('done')
  expect(ios?.outcome).toBe('installed')
  await clock.advance(0)
  expect(toasts.some(t => t.includes('Unlock the phone, then open the app.'))).toBe(true)
  expect(ran.filter(r => r.includes('process launch'))).toEqual([])
  expect(state.get('connects')).toBeUndefined()
})

test("an install of an app already built is no guess for the next whole build", async ($, on) => {
  const clock = mock.clock(on, { now: NOW })
  mock.store(on)
  on('fs.exists', () => ({ value: false }))
  on('fs.stat', () => { throw new Error('not found') })
  on('process.run', () => ({ value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }))
  let cwd = '/one'
  on('session.cwd', () => ({ value: cwd }))
  on('session.id', () => ({ value: 'test-session' }))
  const state = memoryState(on, {})
  const seen: Array<{ estimateMs: number; estimateIsGuess?: boolean }> = []
  on('tool.call', async () => {
    seen.push((state.get('builds') as Record<string, { estimateMs: number; estimateIsGuess?: boolean }>).iOS!)
    await clock.advance(3_000)
    return { result: { stdout: 'info Installing\nsuccess Successfully launched the app\n', stderr: '', interrupted: false } }
  })
  await $.tool.call({ tool: 'Bash', command: 'npx react-native run-ios --binary-path build/App.app', description: 'Install' })
  // Another folder, with no history of its own: its whole build is still guessed in minutes, not the install's 3 s.
  cwd = '/two'
  await $.tool.call({ tool: 'Bash', command: 'npx react-native run-ios --device "Test iPhone"', description: 'Build' })
  expect(seen[0]).toMatchObject({ estimateMs: 30_000, estimateIsGuess: true })
  expect(seen[1]).toMatchObject({ estimateMs: 4 * 60_000, estimateIsGuess: true })
  await clock.advance(0)
})

test('a build interrupted in the foreground is stopped, not failed', async ($, on) => {
  const clock = mock.clock(on, { now: NOW })
  mock.store(on)
  on('fs.exists', () => ({ value: false }))
  on('process.run', () => ({ value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }))
  on('session.cwd', () => ({ value: '/nowhere' }))
  on('session.id', () => ({ value: 'test-session' }))
  const state = memoryState(on, {})
  on('tool.call', () => ({ result: { stdout: 'info Building\n', stderr: '', interrupted: true } }))
  await $.tool.call({ tool: 'Bash', command: 'npx react-native run-ios', description: 'Build' })
  expect((state.get('builds') as Record<string, { status: string; errorKind?: string }>).iOS).toMatchObject({
    status: 'failed',
    errorKind: 'stopped',
  })
  await clock.advance(0)
})
