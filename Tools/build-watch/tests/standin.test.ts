import { expect, mock, test } from 'claude-code/testing'
import { IPCONFIG_SHIM, WRITE_SHIM, shellQuote, withShim } from '../hooks/register'
import { memoryState } from './state'
import type { TestBody } from 'claude-code/testing'
import type { ConfigRow } from 'claude-code'

type On = Parameters<TestBody>[1]

const NOW = 1_000_000
const BUILD = 'npx react-native run-ios --device "Test iPhone"'
// A made-up home with a space and a quote in it, which the PATH it puts first must survive.
const HOME = "/Users/o'test user"

/** The session around one build command: what runs, what the permission check and the tool are handed. */
function rig(on: On) {
  const clock = mock.clock(on, { now: NOW })
  mock.store(on)
  memoryState(on, {})
  on('fs.exists', () => ({ value: false }))
  on('session.cwd', () => ({ value: '/w/notes-app' }))
  on('session.id', () => ({ value: 'test-session' }))
  const runs: Array<{ argv: string[]; stdin?: string }> = []
  on('process.run', (_, e) => {
    const { argv, init } = e as { argv: string[]; init?: { stdin?: string } }
    runs.push({ argv, stdin: init?.stdin })
    const stdout = argv[2] === 'echo "$HOME"' ? `${HOME}\n` : ''
    return { value: { exitCode: 0, stdout, stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })
  const checked: string[] = []
  on('tool.check', (_, e) => {
    checked.push((e as { input: { command: string } }).input.command)
    return { decision: 'allow' }
  })
  const ran: string[] = []
  on('tool.call', (_, e) => {
    ran.push((e as { command: string }).command)
    return { result: { stdout: '', stderr: '', backgroundOutputPath: '/tmp/ios.output' } }
  })
  // The device rounds the build started: let the one under way end before the test does.
  const settle = () => clock.advance(0)
  return { runs, checked, ran, settle }
}

test('the stand-in is off by default: the build command runs as Claude wrote it, and no file is written', async ($, on) => {
  const { runs, checked, ran, settle } = rig(on)
  await $.tool.call({ tool: 'Bash', command: BUILD, description: 'Build', run_in_background: true })
  await settle()
  expect(ran).toEqual([BUILD])
  expect(checked).toEqual([BUILD])
  expect(runs.some(r => r.argv[2] === WRITE_SHIM)).toBe(false)
})

test('turned on, an iOS build runs with the stand-in first on its PATH, and the permission check sees that', { options: { ipconfigStandIn: true } }, async ($, on) => {
  const { runs, checked, ran, settle } = rig(on)
  await $.tool.call({ tool: 'Bash', command: BUILD, description: 'Build', run_in_background: true })
  await settle()
  const dir = `${HOME}/.claude/build-watch/bin`
  const expected = `export PATH='/Users/o'\\''test user/.claude/build-watch/bin':"$PATH"; ${BUILD}`
  expect(withShim(BUILD, dir)).toBe(expected)
  expect(ran).toEqual([expected])
  // The rewrite comes before Claude Code's permission check: the check is asked about the rewritten command.
  expect(checked).toEqual([expected])
  const write = runs.find(r => r.argv[2] === WRITE_SHIM)
  expect(write?.argv.slice(3)).toEqual(['sh', dir])
  expect(write?.stdin).toBe(IPCONFIG_SHIM)
})

test('turned on, an Android build is left as it is', { options: { ipconfigStandIn: true } }, async ($, on) => {
  const { ran, settle } = rig(on)
  await $.tool.call({ tool: 'Bash', command: '(cd android && ./gradlew :app:installDebug)', description: 'Build', run_in_background: true })
  await settle()
  expect(ran).toEqual(['(cd android && ./gradlew :app:installDebug)'])
})

test('the stand-in answers only getifaddr, by full paths, and is written atomically', () => {
  expect(IPCONFIG_SHIM).toContain('if [ "$1" = getifaddr ]; then')
  expect(IPCONFIG_SHIM).toContain('name=$(/usr/sbin/scutil --get LocalHostName 2>/dev/null)')
  expect(IPCONFIG_SHIM.trimEnd().split('\n').at(-1)).toBe('exec /usr/sbin/ipconfig "$@"')
  expect(WRITE_SHIM).toContain('/bin/mv -f "$tmp" "$1/ipconfig"')
  expect(WRITE_SHIM).not.toContain('cat > "$1/ipconfig"')
  expect(shellQuote("a'b")).toBe(`'a'\\''b'`)
})

/** The `/config` rows as the person has them now: the stand-in's among them, unless `isOn` is null. */
function configRows(on: On, isOn: boolean | null) {
  const theme: ConfigRow = { key: 'theme', label: 'Theme', kind: 'choice', value: 'dark', provider: { plugin: 'engine', tier: 'core' }, isLocked: false }
  const standIn: ConfigRow = {
    key: 'build-watch.ipconfigStandIn',
    label: "Build iOS apps with the Mac's .local name",
    kind: 'boolean',
    value: isOn === true,
    provider: { plugin: 'build-watch', tier: 'user' },
    isLocked: false,
  }
  on('config.list', () => ({ value: isOn === null ? [theme] : [theme, standIn] }))
}

test('turned off after the plugin started, the next iOS build runs as Claude wrote it', { options: { ipconfigStandIn: true } }, async ($, on) => {
  const { runs, ran, settle } = rig(on)
  configRows(on, false)
  await $.tool.call({ tool: 'Bash', command: BUILD, description: 'Build', run_in_background: true })
  await settle()
  expect(ran).toEqual([BUILD])
  expect(runs.some(r => r.argv[2] === WRITE_SHIM)).toBe(false)
})

test('turned on after the plugin started, the next iOS build gets the stand-in', async ($, on) => {
  const { ran, settle } = rig(on)
  configRows(on, true)
  await $.tool.call({ tool: 'Bash', command: BUILD, description: 'Build', run_in_background: true })
  await settle()
  expect(ran).toEqual([`export PATH='/Users/o'\\''test user/.claude/build-watch/bin':"$PATH"; ${BUILD}`])
})

test('on at the start, then no row for it in /config: off, never the value it started with', { options: { ipconfigStandIn: true } }, async ($, on) => {
  const { runs, ran, settle } = rig(on)
  configRows(on, null)
  await $.tool.call({ tool: 'Bash', command: BUILD, description: 'Build', run_in_background: true })
  await settle()
  expect(ran).toEqual([BUILD])
  expect(runs.some(r => r.argv[2] === WRITE_SHIM)).toBe(false)
})
