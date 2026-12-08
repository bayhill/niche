import { expect, mock, test } from 'claude-code/testing'
import { METRO_MAX_BODY, isQuietBuild, pollPace, readCapped } from '../hooks/register'
import { memoryState } from './state'
import type { TestBody } from 'claude-code/testing'

type On = Parameters<TestBody>[1]

const NOW = 1_000_000
const LISTEN = 'lsof -nP -iTCP -sTCP:LISTEN'
const HOME = '/Users/test'
const NICHE = `${HOME}/Library/Application Support/Niche`
const INBOX = `${NICHE}/build-watch/requests/test-session`

test('the pace: never while Niche is up, every second while something is under way, slower while idle', () => {
  const at = { isNicheUp: false, isAppFolder: false, now: NOW, builds: [], connects: [] }
  const running = { status: 'running' as const, endedAt: null, startedAt: NOW - 10_000, logPath: '/tmp/ios.output', outputAt: NOW - 1000 }
  const done = { status: 'done' as const, startedAt: NOW - 5 * 60_000, logPath: null }
  expect(pollPace(at)).toBe('off')
  expect(pollPace({ ...at, isAppFolder: true })).toBe('idle')
  expect(pollPace({ ...at, builds: [running] })).toBe('fast')
  expect(pollPace({ ...at, isAppFolder: true, builds: [running], isNicheUp: true })).toBe('off')
  // After a build: fast while its app reconnects, then slow while its row shows, then nothing outside an app's folder.
  expect(pollPace({ ...at, builds: [{ ...done, endedAt: NOW - 10_000 }] })).toBe('fast')
  expect(pollPace({ ...at, builds: [{ ...done, endedAt: NOW - 60_000 }] })).toBe('idle')
  expect(pollPace({ ...at, builds: [{ ...done, endedAt: NOW - 3 * 60_000 }] })).toBe('off')
  expect(pollPace({ ...at, connects: [{ status: 'connecting', at: NOW - 5000 }] })).toBe('fast')
  expect(pollPace({ ...at, connects: [{ status: 'failed', at: NOW - 5000 }] })).toBe('off')
})

test('a running build that has printed nothing for five minutes drops to the idle pace, and never to fast for good', () => {
  const at = { isNicheUp: false, isAppFolder: false, now: NOW, builds: [], connects: [] }
  const build = { status: 'running' as const, endedAt: null, startedAt: NOW - 20 * 60_000, logPath: '/tmp/ios.output' }
  // Printing: fast. Quiet for under five minutes: still fast, as a healthy build can be.
  expect(pollPace({ ...at, builds: [{ ...build, outputAt: NOW - 1000 }] })).toBe('fast')
  expect(pollPace({ ...at, builds: [{ ...build, outputAt: NOW - 4 * 60_000 }] })).toBe('fast')
  // Quiet for five minutes (killed, or lost in a reload, with no exit line): idle, in an app's folder or not, so the
  // row keeps its phone beside it and the rounds go fast again once it ends.
  expect(pollPace({ ...at, builds: [{ ...build, outputAt: NOW - 5 * 60_000 }] })).toBe('idle')
  expect(pollPace({ ...at, isAppFolder: true, builds: [{ ...build, outputAt: NOW - 30 * 60_000 }] })).toBe('idle')
  // Nothing printed at all: counted from its start.
  expect(isQuietBuild({ ...build, startedAt: NOW - 4 * 60_000 }, NOW)).toBe(false)
  expect(isQuietBuild({ ...build, startedAt: NOW - 6 * 60_000 }, NOW)).toBe(true)
  // In the foreground, or lost in a reload, no output is read: from its start too.
  expect(isQuietBuild({ status: 'running', startedAt: NOW - 6 * 60_000 }, NOW)).toBe(true)
  expect(isQuietBuild({ status: 'running', startedAt: NOW - 60_000 }, NOW)).toBe(false)
  // A quiet build beside one that prints: fast for the one that prints.
  expect(pollPace({ ...at, builds: [build, { ...build, startedAt: NOW - 1000, outputAt: NOW - 500 }] })).toBe('fast')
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
    /** Request files from Niche in this session's inbox, by name: each is read once, then removed. */
    requests?: Map<string, string>
    /** Holds a command until the promise it returns settles. */
    hold?: (command: string) => Promise<void> | undefined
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
    const request = path.startsWith(`${INBOX}/`) ? o.requests?.get(path.slice(INBOX.length + 1)) : undefined
    if (request !== undefined) return { value: request }
    if (path === `${NICHE}/build-watch/niche.json`) return { value: JSON.stringify({ pid: 4242, updatedAt: clock.now() }) }
    throw new Error('not found')
  })
  on('fs.exists', (_, e) => {
    const path = (e as { path: string }).path
    return { value: path === NICHE || (isApp && path === `${cwd}/ios`) }
  })
  on('fs.write', () => ({ value: undefined }))
  on('fs.list', (_, e) => {
    const path = (e as { path: string }).path
    return { value: path === INBOX ? [...(o.requests?.keys() ?? [])].map(name => ({ name, kind: 'file' as const, size: 64, mtimeMs: NOW, isLink: false })) : [] }
  })
  // Only where a test brings requests: the test kit of Claude Code 2.1.331 knows no `fs.remove`, and would load none
  // of this file's tests.
  const requests = o.requests
  if (requests !== undefined) {
    on('fs.remove', (_, e) => {
      const path = (e as { path: string }).path
      if (path.startsWith(`${INBOX}/`)) requests.delete(path.slice(INBOX.length + 1))
      return { value: undefined }
    })
  }

  const runs: string[] = []
  on('process.run', async (_, e) => {
    const argv = (e as { argv: string[] }).argv
    await o.hold?.(argv.join(' '))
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

test('outside an app folder, a build whose output stops growing drops from a round a second to one every five', async ($, on) => {
  const logs = { '/tmp/ios.output': 'info Building\n' }
  const { clock, rounds } = rig(on, { isNicheUp: false, cwd: '/w/notes', logs })
  on('fs.stat', () => ({ value: { kind: 'file', size: logs['/tmp/ios.output'].length, mtimeMs: NOW, isLink: false } }))
  on('tool.call', () => ({ result: { stdout: '', stderr: '', backgroundOutputPath: '/tmp/ios.output' } }))
  await $.session.start({ cwd: '/w/notes', surface: 'terminal', isInteractive: true })
  await $.tool.call({ tool: 'Bash', command: 'npx react-native run-ios', description: 'Build', run_in_background: true })
  // It prints for a while, then nothing: killed, with no exit line.
  for (let i = 0; i < 6; i++) {
    logs['/tmp/ios.output'] += `info line ${i}\n`
    await clock.advance(10_000)
  }
  const printing = rounds()
  await clock.advance(30_000)
  expect(rounds() - printing).toBeGreaterThanOrEqual(25)
  // Five minutes on, the rounds are every five seconds, and they go on: the row still shows.
  await clock.advance(5 * 60_000)
  const quiet = rounds()
  await clock.advance(60_000)
  expect(rounds() - quiet).toBeGreaterThanOrEqual(10)
  expect(rounds() - quiet).toBeLessThanOrEqual(14)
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

/** Niche's Ask Claude to start it, as a request file in this session's inbox. */
const askStart = (at: number) => JSON.stringify({ version: 1, kind: 'ask-start', at })

test('an ask-start from Niche is answered once a minute at most, and never while a server serves the window', async ($, on) => {
  let isServing = false
  const requests = new Map<string, string>()
  const { clock, state } = rig(on, {
    isNicheUp: true,
    requests,
    answer: command => {
      if (!isServing) return undefined
      if (command === LISTEN) return 'node    50011 test   23u  IPv6 0x1      0t0  TCP *:8081 (LISTEN)\n'
      if (command === 'lsof -a -p 50011 -d cwd -Fn') return 'p50011\nfcwd\nn/w/notes-app\n'
      return undefined
    },
  })
  on('http.fetch', () => ({ value: { status: 200, ok: true, headers: {}, text: '[]' } }))
  const sent: string[] = []
  on('prompt.submit', (_, e) => {
    const text = (e as { text: string }).text
    sent.push(text)
    return { text }
  })
  await $.session.start({ cwd: '/w/notes-app', surface: 'terminal', isInteractive: true })

  // The first is answered, and the plugin notes when.
  requests.set('1.json', askStart(clock.now()))
  await clock.advance(2_000)
  expect(sent.length).toBe(1)
  expect(state.get('askedStart')).toBe(clock.now())
  expect(requests.size).toBe(0)

  // Another within the minute is dropped.
  requests.set('2.json', askStart(clock.now()))
  await clock.advance(2_000)
  expect(sent.length).toBe(1)
  expect(requests.size).toBe(0)

  // A minute on, a server serves this window's folder: dropped too.
  await clock.advance(60_000)
  isServing = true
  requests.set('3.json', askStart(clock.now()))
  await clock.advance(2_000)
  expect(sent.length).toBe(1)

  // And with no server again, answered.
  isServing = false
  requests.set('4.json', askStart(clock.now()))
  await clock.advance(2_000)
  expect(sent.length).toBe(2)
})

test("Metro's list is read up to half a megabyte, as Niche reads it, and no further", async () => {
  let pulled = 0
  async function* pieces(sizes: number[], char = 'a') {
    for (const size of sizes) {
      pulled++
      yield { text: char.repeat(size) }
    }
  }
  expect(METRO_MAX_BODY).toBe(512 * 1024)
  expect(await readCapped(pieces([10, 20]), 100)).toBe('a'.repeat(30))
  expect(await readCapped(pieces([100]), 100)).toBe('a'.repeat(100))
  // Past the cap the loop is left: the pieces after it are never pulled.
  pulled = 0
  expect(await readCapped(pieces([60, 60, 60, 60]), 100)).toBeNull()
  expect(pulled).toBe(2)
  // Counted in bytes, as Swift counts them: 40 two-byte characters are 80 bytes, 60 are 120.
  expect(await readCapped(pieces([40], 'é'), 100)).toBe('é'.repeat(40))
  expect(await readCapped(pieces([60], 'é'), 100)).toBeNull()
  expect(await readCapped(pieces([20], '😀'), 100)).toBe('😀'.repeat(20))
  expect(await readCapped(pieces([30], '😀'), 100)).toBeNull()
})

test('a server whose list runs past the cap counts as not answering', async ($, on) => {
  const { clock, state } = rig(on, {
    isNicheUp: false,
    state: { askedStart: NOW },
    answer: command => {
      if (command === LISTEN) return 'node    50011 test   23u  IPv6 0x1      0t0  TCP *:8081 (LISTEN)\n'
      if (command === 'lsof -a -p 50011 -d cwd -Fn') return 'p50011\nfcwd\nn/w/notes-app\n'
      return undefined
    },
  })
  on('http.fetch', () => ({ value: { status: 200, ok: true, headers: {}, text: `[${' '.repeat(METRO_MAX_BODY)}]` } }))
  await $.session.start({ cwd: '/w/notes-app', surface: 'terminal', isInteractive: true })
  await clock.advance(10_000)
  expect(state.get('askedStart')).toBe(NOW)
})

test('two ask-starts from Niche in overlapping rounds send the prompt once', async ($, on) => {
  const requests = new Map<string, string>()
  // The check whether a server serves the window is held until released, so the next round starts meanwhile.
  let held: Promise<void> | undefined
  let release = () => {}
  const { clock } = rig(on, { isNicheUp: true, requests, hold: command => (command === LISTEN ? held : undefined) })
  on('http.fetch', () => ({ value: { status: 200, ok: true, headers: {}, text: '[]' } }))
  const sent: string[] = []
  on('prompt.submit', (_, e) => {
    const text = (e as { text: string }).text
    sent.push(text)
    return { text }
  })
  await $.session.start({ cwd: '/w/notes-app', surface: 'terminal', isInteractive: true })

  held = new Promise<void>(resolve => (release = resolve))
  requests.set('1.json', askStart(clock.now()))
  await clock.advance(2_000)
  // The first round is held in the check; the second request arrives while it is, and the next tick comes.
  requests.set('2.json', askStart(clock.now()))
  await clock.advance(2_000)
  held = undefined
  release()
  await clock.advance(4_000)
  expect(sent.length).toBe(1)
  expect(requests.size).toBe(0)
})
