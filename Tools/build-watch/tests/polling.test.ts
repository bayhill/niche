import { expect, mock, test } from 'claude-code/testing'
import { pollPace } from '../hooks/register'
import { memoryState } from './state'
import type { TestBody } from 'claude-code/testing'

type On = Parameters<TestBody>[1]

const NOW = 1_000_000
const LISTEN = 'lsof -nP -iTCP -sTCP:LISTEN'
const HOME = '/Users/test'
const NICHE = `${HOME}/Library/Application Support/Niche`

test('the pace: never while Niche is up, every second while something is under way, slower while idle', () => {
  const at = { isNicheUp: false, isAppFolder: false, now: NOW, builds: [], connects: [] }
  const running = { status: 'running' as const, endedAt: null }
  expect(pollPace(at)).toBe('off')
  expect(pollPace({ ...at, isAppFolder: true })).toBe('idle')
  expect(pollPace({ ...at, builds: [running] })).toBe('fast')
  expect(pollPace({ ...at, isAppFolder: true, builds: [running], isNicheUp: true })).toBe('off')
  // After a build: fast while its app reconnects, then slow while its row shows, then nothing outside an app's folder.
  expect(pollPace({ ...at, builds: [{ status: 'done', endedAt: NOW - 10_000 }] })).toBe('fast')
  expect(pollPace({ ...at, builds: [{ status: 'done', endedAt: NOW - 60_000 }] })).toBe('idle')
  expect(pollPace({ ...at, builds: [{ status: 'done', endedAt: NOW - 3 * 60_000 }] })).toBe('off')
  expect(pollPace({ ...at, connects: [{ status: 'connecting', at: NOW - 5000 }] })).toBe('fast')
  expect(pollPace({ ...at, connects: [{ status: 'failed', at: NOW - 5000 }] })).toBe('off')
})

/**
 * A session in an app's folder (or `cwd`, which is none), with Niche installed, running or not. Counts what runs.
 * `logs` are background builds' output, by path.
 */
function rig(
  on: On,
  o: {
    isNicheUp: boolean
    cwd?: string
    logs?: Record<string, string>
    ownStore?: boolean
    state?: Record<string, unknown>
    answer?: (command: string) => string | undefined
  },
) {
  const clock = mock.clock(on, { now: NOW })
  if (o.ownStore !== true) mock.store(on)
  const state = memoryState(on, o.state ?? {})
  const cwd = o.cwd ?? '/w/notes-app'
  const isApp = o.cwd === undefined
  on('session.cwd', () => ({ value: cwd }))
  on('session.id', () => ({ value: 'test-session' }))
  on('session.start', (_, e) => ({ cwd: (e as { cwd: string }).cwd }))
  on('fs.read', (_, e) => {
    const path = (e as { path: string }).path
    if (isApp && path === `${cwd}/package.json`) return { value: JSON.stringify({ name: 'notes-app', dependencies: { 'react-native': '0.80.0' } }) }
    const log = o.logs?.[path]
    if (log !== undefined) return { value: log }
    if (path === `${NICHE}/build-watch/niche.json`) return { value: JSON.stringify({ pid: 4242, updatedAt: clock.now() }) }
    throw new Error('not found')
  })
  on('fs.exists', (_, e) => {
    const path = (e as { path: string }).path
    return { value: path === NICHE || (isApp && path === `${cwd}/ios`) }
  })
  on('fs.write', () => ({ value: undefined }))
  on('fs.list', () => ({ value: [] }))
  const runs: string[] = []
  on('process.run', (_, e) => {
    const argv = (e as { argv: string[] }).argv
    runs.push(argv.join(' '))
    let stdout = o.answer?.(argv.join(' ')) ?? ''
    if (argv[2] === 'echo "$HOME"') stdout = `${HOME}\n`
    // Niche's process is alive only when it is up.
    if (argv[0] === 'ps' && argv[1] === '-p') stdout = o.isNicheUp ? '4242\n' : ''
    return { value: { exitCode: 0, stdout, stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })
  const rounds = () => runs.filter(r => r === LISTEN).length
  return { clock, state, runs, rounds }
}

test('in an app folder with Niche up, the plugin reads no phones: Niche does', async ($, on) => {
  const { clock, runs, rounds } = rig(on, { isNicheUp: true })
  await $.session.start({ cwd: '/w/notes-app', surface: 'terminal', isInteractive: true })
  await clock.advance(30_000)
  expect(rounds()).toBe(0)
  expect(runs.some(r => r.startsWith('ioreg') || r.startsWith('ifconfig') || r.includes('devicectl'))).toBe(false)
  // The session file still gets its branch, read now and then; the Claude process, not found here, is looked for
  // at most every ten seconds.
  expect(runs.filter(r => r.startsWith('git -C /w/notes-app branch')).length).toBeGreaterThan(0)
  expect(runs.filter(r => r.startsWith('ps -A')).length).toBeLessThanOrEqual(4)
})

test('a round that fails is tried again: one error never ends the rounds', async ($, on) => {
  const { clock, rounds } = rig(on, { isNicheUp: false, ownStore: true })
  let failures = 2
  on('store.get', () => {
    if (failures-- > 0) throw new Error('store unavailable')
    return { value: undefined }
  })
  on('store.set', () => ({ value: undefined }))
  await $.session.start({ cwd: '/w/notes-app', surface: 'terminal', isInteractive: true })
  await clock.advance(30_000)
  expect(rounds()).toBeGreaterThanOrEqual(5)
})

test('in an app folder without Niche, idle, a round every five seconds rather than every second', async ($, on) => {
  const { clock, rounds } = rig(on, { isNicheUp: false })
  await $.session.start({ cwd: '/w/notes-app', surface: 'terminal', isInteractive: true })
  await clock.advance(30_000)
  expect(rounds()).toBeGreaterThanOrEqual(5)
  expect(rounds()).toBeLessThanOrEqual(8)
})

test('outside an app folder, a build starts the rounds, and they stop a while after it ends', async ($, on) => {
  const logs = { '/tmp/ios.output': 'info Building\n' }
  const { clock, state, rounds } = rig(on, { isNicheUp: false, cwd: '/w/notes', logs })
  on('fs.stat', () => ({ value: { kind: 'file', size: logs['/tmp/ios.output'].length, mtimeMs: NOW, isLink: false } }))
  on('tool.call', () => ({ result: { stdout: '', stderr: '', backgroundOutputPath: '/tmp/ios.output' } }))
  await $.session.start({ cwd: '/w/notes', surface: 'terminal', isInteractive: true })
  await clock.advance(10_000)
  expect(rounds()).toBe(0)

  await $.tool.call({ tool: 'Bash', command: 'npx react-native run-ios', description: 'Build', run_in_background: true })
  await clock.advance(10_000)
  const whileBuilding = rounds()
  expect(whileBuilding).toBeGreaterThanOrEqual(8)

  logs['/tmp/ios.output'] += 'success Successfully launched the app\n[exited with code 0]\n'
  await clock.advance(3 * 60_000)
  const after = rounds()
  await clock.advance(60_000)
  expect(rounds()).toBe(after)
  expect(state.get('devices')).toBeNull()
})

test('Ask Claude to start it is settled once a server serves the window, and only then', async ($, on) => {
  let isServing = false
  const { clock, state } = rig(on, {
    isNicheUp: false,
    state: { askedStart: NOW },
    answer: command => {
      if (!isServing) return undefined
      if (command === LISTEN) return 'node    50011 test   23u  IPv6 0x1      0t0  TCP *:8081 (LISTEN)\n'
      if (command === 'lsof -a -p 50011 -d cwd -Fn') return 'p50011\nfcwd\nn/w/notes-app\n'
      return undefined
    },
  })
  on('http.fetch', () => ({ value: { status: 200, ok: true, headers: {}, text: '[]' } }))
  await $.session.start({ cwd: '/w/notes-app', surface: 'terminal', isInteractive: true })
  await clock.advance(10_000)
  expect(state.get('askedStart')).toBe(NOW)
  isServing = true
  await clock.advance(10_000)
  expect(state.get('askedStart')).toBeNull()
})
