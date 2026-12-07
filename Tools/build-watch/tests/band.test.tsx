import { expect, mock, test } from 'claude-code/testing'
import { askStartText } from '../hooks/register'
import { memoryState } from './state'
import type { TestBody } from 'claude-code/testing'

type On = Parameters<TestBody>[1]

const BAND = {
  plugin: 'build-watch',
  component: 'AbovePrompt',
  props: {
    hasSurvey: false,
    isCollapsed: false,
    isWorking: false,
    maxRows: 20,
    bodyColumns: 100,
    scroll: { offset: 0, bodyRows: 20 },
    view: {},
  },
} as const

const SURFACES = ['terminal', 'desktop', 'vscode', 'mobile'] as const
const NOW = 1_000_000

/** The band's state as stored, and a clock that stands still. */
function seed(on: On, values: Record<string, unknown>) {
  on('clock.now', () => ({ value: NOW }))
  return memoryState(on, values)
}

const phone = { name: 'Work iPhone', kind: 'iPhone', udid: 'u1', link: 'wifi', isLive: false, port: null }
const devices = (over: Record<string, unknown> = {}) => ({
  list: [phone],
  servers: [
    { port: 8081, branch: 'APP-41-review', isMine: false },
    { port: 8082, branch: 'APP-42-smaller-fixes', isMine: true },
  ],
  macName: 'example-mac.local',
  myBranch: 'APP-42-smaller-fixes',
  checkedAt: NOW,
  ...over,
})

test('a phone on this branch reads live, on every surface', async ($, on) => {
  seed(on, { devices: devices({ list: [{ ...phone, isLive: true, port: 8082 }] }) })
  for (const surface of SURFACES) {
    const ui = await $.ui.mount({ ...BAND, surface })
    expect(await ui.find({ type: 'Text', text: /live from APP-42/ })).toBeDefined()
    await ui.unmount()
  }
})

test('a phone on the other window shows that, and the button to switch', async ($, on) => {
  seed(on, { devices: devices({ list: [{ ...phone, isLive: true, port: 8081 }] }) })
  for (const surface of SURFACES) {
    const ui = await $.ui.mount({ ...BAND, surface })
    expect(await ui.find({ type: 'Text', text: /showing APP-41, not APP-42/ })).toBeDefined()
    expect(await ui.find({ key: 'connect-u1' })).toBeDefined()
    await ui.unmount()
  }
})

test('a phone off the server says why, in plain words', async ($, on) => {
  seed(on, { devices: devices() })
  for (const surface of SURFACES) {
    const ui = await $.ui.mount({ ...BAND, surface })
    expect(await ui.find({ type: 'Text', text: /Opened from the home screen\?/ })).toBeDefined()
    await ui.unmount()
  }
})

test("no app server: Ask Claude to start it, in words of the plugin's own, and nothing run", async ($, on) => {
  seed(on, { devices: devices({ servers: [{ port: 8081, branch: 'APP-41-review', isMine: false }] }) })
  const sent: string[] = []
  on('prompt.submit', (_, e) => {
    const text = (e as { text: string }).text
    sent.push(text)
    return { text }
  })
  const runs: string[][] = []
  on('process.run', (_, e) => {
    runs.push((e as { argv: string[] }).argv)
    return { value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })
  for (const surface of SURFACES) {
    const ui = await $.ui.mount({ ...BAND, surface })
    expect(await ui.find({ type: 'Text', text: /No app server/ })).toBeDefined()
    const askStart = await ui.find({ key: 'ask-start' })
    expect(askStart?.props.label).toBe('Ask Claude to start it')
    // It has Claude run commands: a real click, never a bare 1 at the start of a prompt.
    expect(askStart?.props.hotkey).toBeUndefined()
    await ui.unmount()
  }
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  await ui.press({ key: 'ask-start' })
  expect(sent).toEqual([askStartText()])
  expect(sent[0]).toContain('ask me before running npm install')
  expect(runs).toEqual([])
  await ui.unmount()
})

test('after Ask Claude to start it, the row says Claude was asked, with no button, for a minute', async ($, on) => {
  const state = seed(on, { devices: devices({ servers: [{ port: 8081, branch: 'APP-41-review', isMine: false }] }) })
  on('prompt.submit', (_, e) => ({ text: (e as { text: string }).text }))
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  await ui.press({ key: 'ask-start' })
  expect(state.get('askedStart')).toBe(NOW)
  await ui.unmount()
  const asked = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect(await asked.find({ type: 'Text', text: /Asked Claude to start an app server/ })).toBeDefined()
  expect(await asked.find({ key: 'ask-start' })).toBeUndefined()
  await asked.unmount()
})

test('a minute after Ask Claude to start it, with still no server, the button is back', async ($, on) => {
  seed(on, { devices: devices({ servers: [] }), askedStart: NOW - 61_000 })
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect(await ui.find({ type: 'Text', text: /No app server/ })).toBeDefined()
  expect(await ui.find({ key: 'ask-start' })).toBeDefined()
  await ui.unmount()
})

const running = {
  platform: 'iOS', target: 'Work iPhone', phase: 'Compiling', status: 'running',
  startedAt: NOW - 60_000, now: NOW, endedAt: null, estimateMs: 240_000, error: null, explained: null, logPath: null,
}

test('a build running draws its row and progress bar', async ($, on) => {
  seed(on, { devices: devices({ list: [{ ...phone, isLive: true, port: 8082 }] }), build: running })
  for (const surface of SURFACES) {
    const ui = await $.ui.mount({ ...BAND, surface })
    expect((await ui.find({ type: 'Text', text: /^Building for / }))?.text).toBeDefined()
    // The tree holds a Progress: a tree the surface refused would draw nothing, and the row is there.
    await ui.unmount()
  }
})

test('a failed build says why in plain words, and offers Ask Claude to fix it', async ($, on) => {
  const failed = {
    ...running, status: 'failed', phase: 'Failed', endedAt: NOW,
    error: 'error Failed to build ios project. "xcodebuild" exited with error code \'65\'.',
    explained: 'The build failed inside Xcode, which keeps the reason to itself here. Ask Claude to look at it.',
    logPath: '/tmp/x.output',
  }
  seed(on, { devices: devices({ list: [{ ...phone, isLive: true, port: 8082 }] }), build: failed })
  for (const surface of SURFACES) {
    const ui = await $.ui.mount({ ...BAND, surface })
    expect(await ui.find({ type: 'Text', text: /failed inside Xcode/ })).toBeDefined()
    expect(await ui.find({ key: 'ask-fix' })).toBeDefined()
    await ui.unmount()
  }
})

test('what the version before stored still draws', async ($, on) => {
  // Connects kept by name with no detail, a build with no plain words or log, devices with the
  // old fields and no branch of the window's own.
  seed(on, {
    devices: { ...devices({ list: [{ ...phone, cableAddress: null }] }), isServerUp: true, myBranch: undefined },
    connects: { 'Work iPhone': { status: 'failed', port: 8082, at: NOW - 1000, error: 'old words' } },
    build: {
      platform: 'iOS', target: '', phase: 'Failed', status: 'failed',
      startedAt: NOW - 60_000, now: NOW, endedAt: NOW, estimateMs: 240_000, error: 'error: old',
    },
  })
  for (const surface of SURFACES) {
    const ui = await $.ui.mount({ ...BAND, surface })
    expect(await ui.find({ type: 'Text', text: /iOS build failed/ })).toBeDefined()
    expect(await ui.find({ type: 'Text', text: /Ask Claude to look at it/ })).toBeDefined()
    await ui.unmount()
  }
})

test('key 1 asks Claude to fix a failed build, never dismisses it', async ($, on) => {
  const failed = {
    ...running, status: 'failed', phase: 'Failed', endedAt: NOW,
    error: 'error: x', explained: 'The build stopped with an error. Ask Claude to look at it.', logPath: null,
  }
  seed(on, { devices: devices({ list: [{ ...phone, isLive: true, port: 8082 }] }), build: failed })
  const sent: string[] = []
  on('prompt.submit', (_, e) => {
    const text = (e as { text: string }).text
    sent.push(text)
    return { text }
  })
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  const ask = await ui.find({ key: 'ask-fix' })
  const dismiss = await ui.find({ key: 'dismiss' })
  expect(ask?.props.hotkey).toBe('1')
  expect(dismiss?.props.hotkey).toBeUndefined()
  await ui.press({ key: 'ask-fix' })
  expect(sent[0]).toContain('failed')
  await ui.unmount()
})

test('with no app server and a failed build, key 1 asks Claude to fix the build, not to start a server', async ($, on) => {
  const failed = {
    ...running, status: 'failed', phase: 'Failed', endedAt: NOW,
    error: 'error: x', explained: 'The build stopped with an error. Ask Claude to look at it.', logPath: null,
  }
  seed(on, { devices: devices({ servers: [] }), build: failed })
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect((await ui.find({ key: 'ask-start' }))?.props.hotkey).toBeUndefined()
  expect((await ui.find({ key: 'ask-fix' }))?.props.hotkey).toBe('1')
  await ui.unmount()
})

test('a release copy on Android offers the debug build back, on key 1', async ($, on) => {
  const samsung = { name: 'SM-A556B', kind: 'Android', udid: 'R5', link: 'cable', isLive: false, port: null }
  seed(on, {
    devices: devices({ list: [samsung] }),
    connects: { R5: { status: 'failed', port: 8082, at: NOW - 1000, error: 'The app on your phone is a release copy, which never gets live changes.', detail: null, isRelease: true } },
  })
  const sent: string[] = []
  on('prompt.submit', (_, e) => {
    const text = (e as { text: string }).text
    sent.push(text)
    return { text }
  })
  for (const surface of SURFACES) {
    const ui = await $.ui.mount({ ...BAND, surface })
    expect(await ui.find({ type: 'Text', text: /release copy/ })).toBeDefined()
    expect((await ui.find({ key: 'debug-R5' }))?.props.hotkey).toBe('1')
    await ui.unmount()
  }
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  await ui.press({ key: 'debug-R5' })
  expect(sent[0]).toContain('debug build back on SM-A556B (adb serial R5), for the app server on port 8082')
  await ui.unmount()
})

