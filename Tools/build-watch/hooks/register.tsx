import { atom, read, update } from 'claude-code'
import type { ConfigRow, EngineInterface, Register } from 'claude-code'

import type { Build, Connect, Device, Outcome } from '../types'

// The build before an iOS and an Android build could run side by side: read once, then moved into `builds`.
const build = atom({ plugin: 'build-watch', key: 'build' } as const, null)
// One build per platform, so an iOS and an Android build run and finish side by side.
const builds = atom({ plugin: 'build-watch', key: 'builds' } as const, {})
const devices = atom({ plugin: 'build-watch', key: 'devices' } as const, null)
const connects = atom({ plugin: 'build-watch', key: 'connects' } as const, {})
const nicheUp = atom({ plugin: 'build-watch', key: 'nicheUp' } as const, false)
const askedStart = atom({ plugin: 'build-watch', key: 'askedStart' } as const, null)

type Platform = Build['platform']

/** Every build this session follows: one per platform, the newest first. A stored single build counts too. */
async function allBuilds($: EngineInterface): Promise<Build[]> {
  const byPlatform = { ...(await read($, builds)) }
  const old = await read($, build)
  if (old !== null && byPlatform[old.platform] === undefined) byPlatform[old.platform] = old
  return Object.values(byPlatform)
    .filter((b): b is Build => b !== undefined)
    .sort((a, b) => b.startedAt - a.startedAt)
}

async function buildOf($: EngineInterface, platform: Platform): Promise<Build | null> {
  return (await allBuilds($)).find(b => b.platform === platform) ?? null
}

/** Change one platform's build; null forgets it. */
async function setBuild($: EngineInterface, platform: Platform, change: (b: Build | null) => Build | null): Promise<void> {
  const before = await buildOf($, platform)
  const after = change(before)
  await update($, builds, xs => {
    const next = { ...xs }
    if (after === null) delete next[platform]
    else next[platform] = after
    return next
  })
  const old = await read($, build)
  if (old !== null && old.platform === platform) await update($, build, () => null)
}

// The device rounds: every second while something is under way, every few seconds while idle in an app's folder.
const FAST_POLL_MS = 1000
const IDLE_POLL_MS = 5000
// devicectl and the branches, read at most this often.
const SLOW_POLL_MS = 10_000
// A finished build's row stays this long, with its phone's state beside it.
const DONE_SHOWN_MS = 2 * 60_000
// After an install the app restarts and reconnects: give it this long before saying it is not live.
const RECONNECT_GRACE_MS = 15_000
// After Connect restarts the app, how long it has to reach the app server before we say it failed.
const CONNECT_WAIT_MS = 30_000
// After Ask Claude to start it, how long the row says it asked, with no button, unless a server shows first.
const ASKED_START_MS = 60_000
// A build said to be running that has printed nothing for this long (or nothing since it started) no longer keeps
// the rounds at every second: it may have been killed, or lost in a reload, and never print its exit line. A
// healthy build can be quiet for minutes (the React Native CLI prints little while Xcode compiles), so it drops to
// the idle pace, not off, and the rounds go fast again once it ends.
const QUIET_BUILD_MS = 5 * 60_000
// A first build's guess, before this folder has built that kind of build for that platform.
const DEFAULT_ESTIMATE_MS = { iOS: 4 * 60_000, Android: 3 * 60_000 }
/** The fixed guess for putting an app already built on a phone: seconds, not minutes. */
const DEFAULT_INSTALL_ESTIMATE_MS = 30_000
// How many past build times an estimate is the median of.
const HISTORY_LENGTH = 8
const TAIL_BYTES = 256 * 1024
const ADB_PATHS = ['adb', '/opt/homebrew/share/android-commandlinetools/platform-tools/adb']

// ─── Builds ────────────────────────────────────────────────────────────────

// A command that builds and installs an app: the React Native CLI, the npm
// scripts around it, or Gradle's assemble/install tasks.
const BUILD_COMMAND =
  /react-native\s+run-(ios|android)|npm\s+run\s+(ios|android):|gradlew\b[^|;&]*\b(assemble|install)\w*/

// Text a command only writes or searches for, never runs: a heredoc's body, a quoted string, or a comment.
const ANY_TEXT = /<<-?\s*(['"]?)(\w+)\1[^\n]*\n[\s\S]*?\n\s*\2(?=\s|$)|'[^']*'|"(?:[^"\\]|\\.)*"|(?<![^\s;&|()])#[^\n]*/g

/**
 * The command with its quoted text, heredocs and comments blanked to the same length, and a line continued with
 * `\` joined to the next, so a match's place is the same in both and every step is on one line.
 */
function masked(command: string): string {
  return command.replace(ANY_TEXT, text => text.replace(/[^\n]/g, '_')).replace(/\\\n/g, '__')
}

type Step = { start: number; end: number; sentOff: boolean }

/**
 * A command's steps, split at `&&`, `||`, `;`, a line, or a lone `&`, inside groups too. A step is sent off on its own
 * when a lone `&` ends it, or ends a group it is in (`( … ) &`, `{ …; } &`, `( … & )`), unless a later step is `wait`,
 * which waits for it. The `&` of a redirect (`2>&1`, `&>`, `>&2`, `<&-`, `|&`) ends nothing.
 */
function stepsOf(plain: string): Step[] {
  const steps: Array<{ start: number; end: number; ender: string; groups: number[] }> = []
  // Each group's ender, once known; the groups open now; and, by depth, groups closed and still awaiting theirs.
  const groupEnder: string[] = []
  const open: number[] = []
  const closed: number[][] = [[]]
  let start = 0
  const endStep = (end: number, ender: string): void => {
    steps.push({ start, end, ender, groups: [...open] })
    for (const g of closed[open.length] ?? []) groupEnder[g] = ender
    closed[open.length] = []
  }
  // `$( … )` and `${ … }` are words, not groups: their brackets are skipped whole, nested ones too.
  const kinds: Array<'group' | 'word'> = []
  let words = 0
  for (let i = 0; i < plain.length; i++) {
    const c = plain[i]
    if ((c === '(' || c === '{') && plain[i - 1] === '$') {
      kinds.push('word')
      words++
      continue
    }
    // A brace is a group only as a word of its own (`{ …; }`), not in `file.{a,b}`.
    if (c === '(' || (c === '{' && /[\s;&|(]|^$/.test(plain[i - 1] ?? '') && /\s/.test(plain[i + 1] ?? ''))) {
      if (words > 0) { kinds.push('word'); words++; continue }
      kinds.push('group')
      open.push(groupEnder.length)
      groupEnder.push('')
      closed[open.length] = []
      continue
    }
    if ((c === ')' || c === '}') && kinds.length > 0) {
      if (kinds.pop() === 'word') { words--; continue }
      endStep(i, '')
      start = i + 1
      const g = open.pop() as number
      closed[open.length].push(g)
      continue
    }
    const two = plain.slice(i, i + 2)
    let ender: string | null = null
    if (two === '&&' || two === '||') ender = two
    else if (c === ';' || c === '\n') ender = c
    else if (c === '&' && !/[<>&|]/.test(plain[i - 1] ?? '') && !/[&>]/.test(plain[i + 1] ?? '')) ender = '&'
    if (ender === null || words > 0) continue
    endStep(i, ender)
    i += ender.length - 1
    start = i + 1
  }
  endStep(plain.length, '')
  const isWait = (step: { start: number; end: number }): boolean =>
    /^[\s({]*wait\b/.test(plain.slice(step.start, step.end))
  const lastWait = steps.reduce((at, step, i) => (isWait(step) ? i : at), -1)
  return steps.map((step, i) => ({
    start: step.start,
    end: step.end,
    sentOff: i > lastWait && (step.ender === '&' || step.groups.some(g => groupEnder[g] === '&')),
  }))
}

/**
 * The step of a command that builds in the foreground, as the command gives it: the first that is not sent off
 * (`./gradlew assembleDebug > log &`, `nohup … &`, `( … ) &`). `null` when no step builds, or when every build is
 * sent off: the command then ends in seconds while the build goes on, so its end says nothing of the build's, and
 * such a build is not followed rather than shown as built when it has barely begun.
 */
export function buildStep(command: string): string | null {
  const plain = masked(command)
  const step = stepsOf(plain).find(s => !s.sentOff && BUILD_COMMAND.test(plain.slice(s.start, s.end)))
  return step ? command.slice(step.start, step.end) : null
}

// A Simulator's UDID is a plain UUID; a real iPhone's or iPad's is 8-16 hex digits, or 40 without dashes.
const SIMULATOR_UDID = /^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$/i

/**
 * A build, the device it names (`--device "…"`, `--deviceId …`, `--udid …` or `--simulator "…"`, empty when none),
 * and whether that is a Simulator or an Android emulator: not a phone, so never matched to one, and never guessed as
 * the only phone in reach. A Simulator is known by its UDID's shape whichever flag gives it, and the React Native
 * CLI's `run-ios` with no device at all builds for the Simulator. A bare `--device` is the first phone plugged in,
 * and `--list-devices` or `--interactive` lets the person pick one, so neither is the Simulator.
 *
 * Only the build's own step is read (`buildStep`), and quoted text only as a flag's value: a heredoc or a `grep` that
 * mentions `run-ios` or `--simulator` says nothing about where the build goes.
 */
export function detectBuild(command: string): { platform: Build['platform']; target: string; onSimulator: boolean } | null {
  const step = buildStep(command)
  if (step === null) return null
  const plain = masked(step)
  const isIos = /run-ios|run\s+ios:/.test(plain)
  // A flag's value, never the next flag: `--device --mode Release` names no device. The flag itself is found in
  // the blanked step, its value read from the real one.
  const flag = /--(deviceId|device|udid|simulator)(?=[=\s]|$)/.exec(plain)
  const value = flag ? /^[=\s]+(?!--)(?:"([^"]+)"|'([^']+)'|(\S+))/.exec(step.slice(flag.index + flag[0].length)) : null
  const target = value ? (value[1] ?? value[2] ?? value[3] ?? '') : ''
  const choosesDevice = flag !== null || /--(list-devices|interactive)\b/.test(plain)
  const onSimulator =
    flag?.[1] === 'simulator' || SIMULATOR_UDID.test(target) || /^emulator-\d+$/.test(target)
    || (/react-native\s+run-ios/.test(plain) && !choosesDevice)
  return { platform: isIos ? 'iOS' : 'Android', target, onSimulator }
}

/** Where a build went, in words: its device, the Simulator or the emulator, or `null` when it named none. */
export function placeOf(b: Pick<Build, 'platform' | 'target' | 'onSimulator'>): string | null {
  if (b.onSimulator === true) return b.platform === 'iOS' ? 'the Simulator' : 'the emulator'
  return b.target || null
}

/**
 * A step that builds the app natively, before an install of what it built: Gradle's assemble, install or bundle
 * tasks (`./gradlew clean`, `--stop` and a file named `gradlew.log` build nothing), xcodebuild, React Native's,
 * Expo's or EAS's build, fastlane, or a package script named for a platform and a build ("android:build",
 * "build:ios"). A plain `yarn build` builds JavaScript, not the app.
 */
const NATIVE_BUILD_STEP = new RegExp(
  [
    /(?:^|[\s(])(?:\S*\/)?gradlew?(?=\s)[^|]*?\s:?(?:[\w-]+:)*(?:assemble|install|bundle)\w*/.source,
    /(?:^|[\s(])xcodebuild\b(?![^|]*\s-(?:version|list|showsdks|showBuildSettings|showdestinations)\b)/.source,
    /\breact-native\s+(?:build-(?:android|ios)|run-(?:android|ios))\b/.source,
    /\bexpo\s+run:(?:android|ios)\b/.source,
    /\beas\s+build\b/.source,
    /(?:^|[\s(])fastlane\s+\w/.source,
    /\b(?:npm|pnpm|bun)\s+run\s+(?:[\w.-]*:)*(?:(?:android|ios)[\w:.-]*(?:build|assemble|bundle|archive|release)|(?:build|assemble|bundle|archive|release)[\w:.-]*(?:android|ios))/.source,
    /\byarn\s+(?:run\s+)?(?:[\w.-]*:)*(?:(?:android|ios)[\w:.-]*(?:build|assemble|bundle|archive|release)|(?:build|assemble|bundle|archive|release)[\w:.-]*(?:android|ios))/.source,
  ].join('|'),
  'i',
)

/**
 * Whether a command only puts an app already built on a phone: the install is a step that runs the app
 * (`BUILD_COMMAND`) and names `--binary-path`, and no step before it builds the app natively (`NATIVE_BUILD_STEP`),
 * nor runs it without `--binary-path`, which builds it. Quoted text (a commit message, a heredoc, a grep pattern) is
 * no step; what comes after the install (a pipe to `tail`, an `adb` check) does not build what was installed.
 */
function installsOnly(command: string): boolean {
  // `ANY_TEXT` in one pass, left to right, so a quote inside the other kind ("it's") is text, not a string's start.
  const steps = command.replace(ANY_TEXT, "''").split(/&&|\|\||;|\n/)
  const at = steps.findIndex(step => BUILD_COMMAND.test(step) && /--binary-path\b/.test(step))
  return (
    at >= 0 &&
    !steps.slice(0, at).some(step => NATIVE_BUILD_STEP.test(step) || (BUILD_COMMAND.test(step) && !/--binary-path\b/.test(step)))
  )
}

/**
 * What sort of build a command runs, for its estimate: one that only builds (Gradle's assemble), one that also
 * installs and opens the app, each in debug or release, or one that only installs an app already built
 * (`installsOnly`). Builds of one sort take alike; of another, not.
 */
export function buildKind(command: string): string {
  if (installsOnly(command)) return 'install'
  const assembleOnly = /gradlew\b[^|;&]*\bassemble\w*/.test(command) && !/\binstall\w*|react-native\s+run-|npm\s+run\s/.test(command)
  const release = /--mode[=\s]+["']?release|--configuration[=\s]+["']?release|--variant[=\s]+["']?release|(assemble|install)Release/i.test(command)
  return `${assembleOnly ? 'assemble' : 'run'}${release ? '-release' : ''}`
}

/** The main checkout a linked worktree's `.git` file ("gitdir: <main>/.git/worktrees/<name>") points into. */
export function mainCheckout(gitFile: string, dir: string): string | null {
  const line = gitFile.split('\n').find(l => l.startsWith('gitdir:'))
  if (line === undefined) return null
  let target = line.slice('gitdir:'.length).trim()
  if (!target.startsWith('/')) target = `${dir}/${target}`
  const at = target.indexOf('/.git/worktrees/')
  if (at <= 0) return null
  // "a/b/../c" as "a/c": one key per project however the file names it.
  const parts: string[] = []
  for (const part of target.slice(0, at).split('/')) {
    if (part === '..') parts.pop()
    else if (part !== '.' && part !== '') parts.push(part)
  }
  return `/${parts.join('/')}`
}

/**
 * The project a folder's builds count towards: the repository it is in, and for a worktree the repository it
 * belongs to, so every worktree of a project learns from the others. The folder itself outside any repository.
 */
async function projectOf($: EngineInterface, folder: string): Promise<string> {
  let dir = folder.replace(/\/+$/, '')
  while (dir.length > 1) {
    try {
      const { kind } = await $.fs.stat(`${dir}/.git`)
      if (kind === 'file') return mainCheckout(String(await $.fs.read(`${dir}/.git`)), dir) ?? dir
      return dir
    } catch {
      dir = dir.slice(0, dir.lastIndexOf('/'))
    }
  }
  return folder
}

/**
 * The store key of a project's past build times, per platform and sort of build. Version 2: before it, an install
 * of an app already built was counted as a whole build, and its seconds kept the next build's guess at seconds.
 * Those times are left behind, not read.
 */
export function historyKey(folder: string, platform: Build['platform'], kind: string): string {
  return `durations:v2:${folder}:${platform}:${kind}`
}

/** The store key of the last whole build's time on a platform, anywhere: a new folder's first guess. Version 2, as above. */
export function lastBuildKey(platform: Build['platform']): string {
  return `last-v2-${platform}`
}

/**
 * How long a build will take: the median of this folder's past builds of the same sort, newest last. Without any,
 * the last build of that platform anywhere, else a fixed guess; either is only a guess, and says so. An install of an
 * app already built takes seconds, so the last whole build says nothing of it: its guess is its own.
 */
export function estimateOf(
  history: unknown,
  lastAnywhere: unknown,
  platform: Build['platform'],
  kind = 'run',
): { estimateMs: number; estimateIsGuess: boolean } {
  const times = Array.isArray(history) ? history.filter((x): x is number => typeof x === 'number' && x > 0) : []
  if (times.length > 0) {
    const sorted = [...times].sort((a, b) => a - b)
    const mid = Math.floor(sorted.length / 2)
    const median = sorted.length % 2 === 1 ? sorted[mid]! : (sorted[mid - 1]! + sorted[mid]!) / 2
    return { estimateMs: Math.round(median), estimateIsGuess: false }
  }
  if (kind === 'install') return { estimateMs: DEFAULT_INSTALL_ESTIMATE_MS, estimateIsGuess: true }
  const estimateMs = typeof lastAnywhere === 'number' && lastAnywhere > 0 ? lastAnywhere : DEFAULT_ESTIMATE_MS[platform]
  return { estimateMs, estimateIsGuess: true }
}

/** `history` with `took` added at the end, keeping the newest `HISTORY_LENGTH`. */
export function withBuildTime(history: unknown, took: number): number[] {
  const times = Array.isArray(history) ? history.filter((x): x is number => typeof x === 'number' && x > 0) : []
  return [...times, took].slice(-HISTORY_LENGTH)
}

// ─── Estimates, v3 ─────────────────────────────────────────────────────────
//
// Each project keeps its own past builds per platform, sort of build and place (a phone or tablet, or a Simulator or
// emulator: they build for different targets and take apart), each with what was seen of it. Nothing here is a number
// from one project: every comparison is with the project's own past builds.

/** One past build: how long it took, until its "Built" marker, whether the target's build products were there before
 * it (null: unknown), and, for Gradle, how many task lines it printed (only when read from its first byte). */
export type BuildRecord = { ms: number; builtMs?: number; cold?: boolean | null; tasks?: number }

export type Place = 'device' | 'simulator' | 'unknown'

/**
 * Where a build goes, for its history: a phone or tablet, or a Simulator or emulator; `unknown` for a build whose
 * command doesn't say (a package script, which picks its own target), kept apart from both.
 */
export function placeKey(b: Pick<Build, 'onSimulator' | 'place'>): Place {
  if (b.place !== undefined) return b.place
  return b.onSimulator === true ? 'simulator' : 'device'
}

/** Where a build command sends its build: `unknown` for a package script that names no device. */
export function placeOfCommand(command: string, found: { onSimulator: boolean; target: string }): Place {
  const step = masked(buildStep(command) ?? command)
  if (/\bnpm\s+run\s/.test(step) && found.target === '' && !found.onSimulator) return 'unknown'
  return found.onSimulator ? 'simulator' : 'device'
}

/** The store key of a project's past builds, version 3: also by place, and records rather than bare times. */
export function historyKeyV3(folder: string, platform: Build['platform'], kind: string, place: Place): string {
  return `durations:v3:${folder}:${platform}:${kind}:${place}`
}

/** The records in a stored value, newest last; anything malformed left out. */
export function recordsOf(value: unknown): BuildRecord[] {
  if (!Array.isArray(value)) return []
  return value.flatMap((r): BuildRecord[] => {
    if (typeof r !== 'object' || r === null) return []
    const x = r as Record<string, unknown>
    if (typeof x.ms !== 'number' || !(x.ms > 0)) return []
    const rec: BuildRecord = { ms: x.ms }
    if (typeof x.builtMs === 'number' && x.builtMs > 0 && x.builtMs <= x.ms) rec.builtMs = x.builtMs
    if (typeof x.cold === 'boolean') rec.cold = x.cold
    if (typeof x.tasks === 'number' && x.tasks > 0) rec.tasks = x.tasks
    return [rec]
  })
}

/**
 * `history` with `rec` added at the end, keeping the newest `HISTORY_LENGTH` of each class (cold, warm, unknown) apart:
 * warm builds, the common ones, never push out the rarer cold ones.
 */
export function withRecord(history: unknown, rec: BuildRecord): BuildRecord[] {
  const all = [...recordsOf(history), rec]
  const counts = new Map<string, number>()
  const kept: BuildRecord[] = []
  for (let i = all.length - 1; i >= 0; i--) {
    const r = all[i]!
    const cls = String(r.cold ?? null)
    const n = counts.get(cls) ?? 0
    if (n >= HISTORY_LENGTH) continue
    counts.set(cls, n + 1)
    kept.unshift(r)
  }
  return kept
}

export function median(xs: number[]): number {
  const sorted = [...xs].sort((a, b) => a - b)
  const mid = Math.floor(sorted.length / 2)
  return sorted.length % 2 === 1 ? sorted[mid]! : (sorted[mid - 1]! + sorted[mid]!) / 2
}

// How many of the newest records an estimate is the median of, and how many make it more than a guess.
const ESTIMATE_WINDOW = 5
const ESTIMATE_SURE = 2

/**
 * A build's estimate, and what the build can revise it with while it runs, all from this project's own past builds:
 *
 * - The median of the newest builds here (this platform, sort and place) of the same class (target built before or
 *   not), once there are two; one alone is a guess. With the class known but none of it here, all here as a guess:
 *   a cold build is never given a warm-built estimate as if it were sure. With the class unknown, all here: sure
 *   once there are two and none here was told apart (package scripts, installs), else a guess.
 * - With none here, the nearest that has some, each a guess: the other place, then the older history without places
 *   (version 2: sure once it has two, but never for a build known to be cold), the last build of the platform
 *   anywhere, a fixed guess.
 * - `coldMs`: here, the builds with nothing built before, for a build that outruns a warm estimate.
 * - `tailMs`: here, how long from "Built" to the end (install, open).
 * - `tasksTotal`: here, the Gradle task lines of the same class, when they agree (within a tenth).
 */
export function estimateFor(x: {
  here: unknown
  otherPlace: unknown
  v2: unknown
  lastAnywhere: unknown
  platform: Build['platform']
  kind: string
  cold: boolean | null
}): { estimateMs: number; estimateIsGuess: boolean; coldMs: number | null; tailMs: number | null; tasksTotal: number | null } {
  const here = recordsOf(x.here)
  const sameClass = x.cold === null ? [] : here.filter(r => r.cold === x.cold)
  const newest = (rs: BuildRecord[]) => rs.slice(-ESTIMATE_WINDOW)
  const colds = here.filter(r => r.cold === true)
  const coldMs = colds.length > 0 ? Math.round(median(newest(colds).map(r => r.ms))) : null
  const tails = here.filter(r => r.builtMs !== undefined).map(r => r.ms - r.builtMs!)
  const tailMs = tails.length > 0 ? Math.round(median(tails.slice(-ESTIMATE_WINDOW))) : null
  const counted = (x.cold === null ? here : sameClass).filter(r => r.tasks !== undefined).map(r => r.tasks!).slice(-ESTIMATE_WINDOW)
  const tasksTotal =
    counted.length >= ESTIMATE_SURE && Math.max(...counted) <= Math.min(...counted) * 1.1 ? Math.round(median(counted)) : null
  const extras = { coldMs, tailMs, tasksTotal }
  const of = (rs: BuildRecord[], guess: boolean) => ({ estimateMs: Math.round(median(newest(rs).map(r => r.ms))), estimateIsGuess: guess, ...extras })
  if (sameClass.length >= ESTIMATE_SURE) return of(sameClass, false)
  if (sameClass.length > 0) return of(sameClass, true)
  // A start that can't be told goes by all here, sure only where nothing here was told apart either (package scripts,
  // installs): where some were, it may be the cold one, as a first build in a new clone or worktree is.
  if (here.length >= ESTIMATE_SURE) return of(here, x.cold !== null || here.some(r => typeof r.cold === 'boolean'))
  if (here.length > 0) return of(here, true)
  const other = recordsOf(x.otherPlace)
  const otherClass = x.cold === null ? [] : other.filter(r => r.cold === x.cold)
  if (otherClass.length > 0) return of(otherClass, true)
  if (other.length > 0) return of(other, true)
  const old = estimateOf(x.v2, x.lastAnywhere, x.platform, x.kind)
  const v2Times = Array.isArray(x.v2) ? x.v2.filter(t => typeof t === 'number' && t > 0).length : 0
  // The older times mix cold and warm builds: a build known to be cold is never sure on them.
  return { estimateMs: old.estimateMs, estimateIsGuess: v2Times < ESTIMATE_SURE || x.cold === true, ...extras }
}

// The guess curve's time constant when a build has no estimate at all.
const GUESS_TAU_MS = 180_000

/**
 * A guess's ring: `1 - exp(-elapsed / τ)`, τ the guess's own estimate (180 s when it has none). About 63% at the
 * estimate, and slower after it, since a guess may well be short. Niche draws a guess with the same formula.
 */
export function guessFraction(elapsedMs: number, estimateMs?: number | null): number {
  const tau = typeof estimateMs === 'number' && estimateMs > 0 ? estimateMs : GUESS_TAU_MS
  return 1 - Math.exp(-Math.max(0, elapsedMs) / tau)
}

// The phases a build is still compiling in, and those that come once it is built.
const COMPILING = new Set(['Starting', 'Compiling', 'Packaging'])
const BUILT = new Set(['Built', 'Installing on the device', 'Opening the app'])
// A line only a build that is compiling prints (the markers of the Compiling phase).
const COMPILE_MARKER = /info Building|Build settings from command line|^> Task :/m

/**
 * A running build's estimate now: once revised on what is settled (`revisedEstimateMs`, never a guess), that, else
 * the one it started with.
 */
export function currentEstimate(b: Pick<Build, 'estimateMs' | 'estimateIsGuess' | 'revisedEstimateMs'>): { estimateMs: number; isGuess: boolean } {
  return typeof b.revisedEstimateMs === 'number' && b.revisedEstimateMs > 0
    ? { estimateMs: b.revisedEstimateMs, isGuess: false }
    : { estimateMs: b.estimateMs, isGuess: b.estimateIsGuess === true }
}

/**
 * Where a running build is: the further of its time along its estimate (along the curve for a guess) and what it has
 * shown of itself, once built (its time to then plus this place's own tail) or, for Gradle while compiling, its task
 * lines of the project's usual count with that tail after. Never back from where it was (`prev`), never past 95%
 * before it ends: so a build ahead of its usual pace shows it, and one behind waits almost full.
 */
export function progressOf(x: {
  elapsedMs: number
  estimateMs: number
  isGuess: boolean
  phase: string
  builtElapsedMs: number | null
  tailMs: number | null
  tasksSeen: number | null
  tasksTotal: number | null
  prev: number
}): number {
  const byTime = x.isGuess ? guessFraction(x.elapsedMs, x.estimateMs) : x.elapsedMs / Math.max(1, x.estimateMs)
  let projected: number | null = null
  if (x.builtElapsedMs !== null && x.tailMs !== null) {
    projected = x.builtElapsedMs + x.tailMs
  } else if (COMPILING.has(x.phase) && x.tasksSeen !== null && x.tasksTotal !== null && x.tailMs !== null && x.tasksSeen >= x.tasksTotal * 0.05) {
    projected = x.elapsedMs / Math.min(1, x.tasksSeen / x.tasksTotal) + x.tailMs
  }
  const byWhatItShows = projected === null ? 0 : x.elapsedMs / Math.max(1, projected)
  return Math.min(0.95, Math.max(x.prev, byTime, byWhatItShows, 0))
}

/**
 * A running build's estimate revised on what is settled, or null to keep it: once built, its time to then plus this
 * place's own tail; still compiling past it, the project's own cold time when that is longer.
 */
export function settledEstimate(x: {
  elapsedMs: number
  estimateMs: number
  phase: string
  builtElapsedMs: number | null
  tailMs: number | null
  coldMs: number | null
}): number | null {
  if (x.builtElapsedMs !== null && x.tailMs !== null) {
    const ms = Math.round(x.builtElapsedMs + x.tailMs)
    return ms === x.estimateMs ? null : ms
  }
  if (COMPILING.has(x.phase) && x.elapsedMs > x.estimateMs && x.coldMs !== null && x.coldMs > x.elapsedMs) return x.coldMs
  return null
}

/** Gradle's task lines in a build's output ("> Task :app:compileDebugKotlin"). */
export function taskLines(text: string): number {
  return (text.match(/^> Task :/gm) ?? []).length
}

/**
 * Whether the target's build products were there before a build (false: a first, cold build), from one command
 * with a time limit. It says `unknown` unless it is sure: a build folder set elsewhere, a project laid out otherwise.
 * Its arguments: the folder, the platform, the configuration as `configOf` gives it, and iOS's sdk.
 *
 * - iOS: in Xcode's DerivedData, the folder whose info.plist names this project's own workspace (App.xcworkspace or
 *   ios/App.xcworkspace, never one in a worktree or a project inside it) and that has built products at all: warm
 *   with an app built for the configuration and target (iphoneos or iphonesimulator), else cold.
 * - Android: in android/app/build/outputs/apk, an .apk named for the variant (`app-staging-debug.apk`, flavours a
 *   folder deeper): warm with one, cold only when the folder holds no .apk at all. With no such folder, or only
 *   other .apks in it (another variant's, or a flavour's under another name), unknown. Matched by name only, inside
 *   that folder: the project's path is never read as a pattern.
 */
export function coldCheckScript(): string {
  return [
    'folder="$1"; platform="$2"; config="$3"; sdk="$4"',
    'if [ "$platform" = iOS ]; then',
    '  found=""',
    '  for plist in "$HOME"/Library/Developer/Xcode/DerivedData/*/info.plist; do',
    '    [ -f "$plist" ] || continue',
    '    ws=$(sed -n "s|.*<string>\\(.*\\.xcworkspace\\)</string>.*|\\1|p" "$plist" | head -1)',
    '    rel="${ws#"$folder"/}"',
    '    case "$rel" in "$ws" | */*/*) continue ;; esac',
    '    products="$(dirname "$plist")/Build/Products"',
    '    [ -d "$products" ] || continue',
    '    found=1',
    '    for app in "$products/$config-$sdk"/*.app; do [ -d "$app" ] && { echo warm; exit 0; }; done',
    '  done',
    '  [ -n "$found" ] && echo cold || echo unknown',
    'else',
    '  [ -d "$folder/android/app" ] || { echo unknown; exit 0; }',
    '  out="$folder/android/app/build/outputs/apk"',
    '  cd "$out" 2>/dev/null || { echo unknown; exit 0; }',
    '  apk=$(find . \\( -name "*-$config.apk" -o -name "*-$config-unsigned.apk" \\) 2>/dev/null | head -1)',
    '  [ -n "$apk" ] && { echo warm; exit 0; }',
    '  other=$(find . -name "*.apk" 2>/dev/null | head -1)',
    '  [ -n "$other" ] && echo unknown || echo cold',
    'fi',
  ].join('\n')
}

/** What `coldCheckScript` printed: true for cold, false for warm, null for anything else. */
export function coldOf(output: string | null): boolean | null {
  const word = (output ?? '').trim()
  return word === 'cold' ? true : word === 'warm' ? false : null
}

/**
 * The build configuration a command names, as Xcode and Gradle name what it builds: iOS's as given (`--mode Staging`),
 * Debug by default; Android's variant as its .apk is named (`stagingDebug`: `staging-debug`), debug by default. Read
 * from the build's own step, the flag found where nothing is quoted or a comment. `null` when it can't be read: a
 * value from a variable, or a package script, which picks its own.
 */
export function configOf(command: string, platform: Build['platform']): string | null {
  const step = buildStep(command) ?? command
  const plain = masked(step)
  if (/\b(?:npm|yarn|pnpm|bun)\s+(?:run\s+)?[\w.-]*(?:ios|android)/.test(plain)) return null
  let named: string | null = null
  const flag = /--(?:mode|configuration|variant)(?=[=\s])/.exec(plain)
  if (flag !== null) {
    const value = /^[=\s]+(?:"([^"]*)"|'([^']*)'|(\S+))/.exec(step.slice(flag.index + flag[0].length))
    named = value ? (value[1] ?? value[2] ?? value[3] ?? null) : null
    if (named === null || /[$`]/.test(named) || named === '') return null
  } else {
    named = /\b(?:assemble|install)([A-Z]\w*)/.exec(plain)?.[1] ?? null
  }
  if (platform === 'iOS') return named ?? 'Debug'
  return (named ?? 'debug').replace(/([a-z0-9])([A-Z])/g, '$1-$2').toLowerCase()
}

/** The app-server port a build command names with --port, if any. */
export function buildPort(command: string): number | null {
  const m = /--port[=\s]+(\d+)/.exec(command) ?? /-PreactNativeDevServerPort=(\d+)/.exec(command)
  return m ? Number(m[1]) : null
}

// The markers each tool prints, latest wins: what a designer would call the step.
const PHASES: Array<[RegExp, string]> = [
  [/info Building|Build settings from command line|> Task :/, 'Compiling'],
  [/> Task :app:(package|assemble)\w*/, 'Packaging'],
  [/success Successfully built|BUILD SUCCESSFUL|\*\* BUILD SUCCEEDED \*\*/, 'Built'],
  [/info Installing|Installing the app|> Task :app:install\w*/, 'Installing on the device'],
  [/info Launching|Starting the app|Starting: Intent/, 'Opening the app'],
  [/success Successfully launched|success Installed the app/, 'Opening the app'],
]

const FAILURE =
  /\*\* BUILD FAILED \*\*|error Failed to (build|install|launch)|FAILURE: Build failed|BUILD FAILED in/

const STOPPED_TEXT = 'The build was stopped before it finished.'

export type Reading = {
  phase: string | null
  exitCode: number | null
  error: string | null
  hasFailed: boolean
  /** The app an iOS build launched, by its bundle id. */
  launched: string | null
  /** The app an Android build started, by its package. */
  launchedAndroid: string | null
  /** When it failed: what happened and what to do, in plain words. */
  explained: string | null
  /** The error as a short code, for Niche. */
  errorKind: string | null
  /** Android: installed, but the CLI could not open the app, so the plugin opens it. */
  needsOpening: boolean
  /** iOS: installed, but the phone was locked, so iOS would not let the Mac open the app. Built all the same. */
  lockedAtOpening: boolean
  /** Ended by a signal (Ctrl-C, a kill), not by an error of its own. */
  wasStopped: boolean
}

export function readOutput(text: string): Reading {
  let phase: string | null = null
  let lastIndex = -1
  for (const [pattern, name] of PHASES) {
    for (const m of text.matchAll(new RegExp(pattern.source, 'g'))) {
      if (m.index !== undefined && m.index >= lastIndex) {
        lastIndex = m.index
        phase = name
      }
    }
  }
  const exit = /\[exited with code (\d+)\]/.exec(text)
  const exitCode = exit ? Number(exit[1]) : null
  // The CLI dumps the build's settings as `error export X=Y` lines: they say nothing.
  const lines = text.split('\n').filter(line => !/^\s*error export /.test(line))
  const errorLine =
    lines.find(line => /\berror: /.test(line)) ??
    lines.find(line => FAILURE.test(line) || /^error /.test(line.trim())) ??
    null
  const error = errorLine === null ? null : tidy(errorLine)
  // Android's harmless end: the app installed ("Success"), then the CLI opened it by a screen name
  // the app hasn't got ("Error type 3") and exited 1. The build worked; only the opening didn't.
  const needsOpening =
    /^Success\s*$/m.test(text) && /Error type 3|Activity class \{[^}]*\} does not exist/.test(text) && !/INSTALL_FAILED|BUILD FAILED/.test(text)
  // iOS's like it: the app installed ("Installed the app on the device"), then iOS refused to open it because the
  // phone was locked. Unlocking it is all that is left; building again would cost minutes for nothing.
  const lockedAtOpening =
    /Installed the app on the device/.test(text) && /Failed to launch the app/.test(text) &&
    /reason: Locked|BSErrorCodeDescription = Locked|could not be, unlocked/.test(text) && !/BUILD FAILED/.test(text)
  const hasFailed = !needsOpening && !lockedAtOpening && (FAILURE.test(text) || (exitCode !== null && exitCode !== 0))
  // 130, 137 and 143: interrupted, killed, terminated. A build that stopped on its own error says so first.
  const wasStopped = hasFailed && exitCode !== null && [130, 137, 143].includes(exitCode) && !FAILURE.test(text)
  return {
    phase,
    exitCode,
    error,
    hasFailed,
    launched: launchedApp(text),
    launchedAndroid: launchedAndroidApp(text),
    explained: wasStopped ? STOPPED_TEXT : hasFailed ? explainBuildError(text) : null,
    errorKind: wasStopped ? 'stopped' : hasFailed ? buildErrorKind(text) : null,
    needsOpening,
    lockedAtOpening,
    wasStopped,
  }
}

/** The app an Android build started: `Starting: Intent { cmp=com.example.notesapp/.MainActivity }`. */
export function launchedAndroidApp(output: string): string | null {
  const all = [...output.matchAll(/Starting: Intent \{[^}]*cmp=([\w.]+)\//g)]
  return all.at(-1)?.[1] ?? null
}

/** `adb shell pm list packages`: the project's app, the package that carries its name. */
export function androidPackage(list: string, projectName: string): string | null {
  const squashed = squashName(projectName)
  if (squashed === '') return null
  for (const m of list.matchAll(/^package:([\w.]+)\s*$/gm)) {
    if ((m[1] ?? '').toLowerCase().replace(/[^a-z0-9]/g, '').includes(squashed)) return m[1] ?? null
  }
  return null
}

const squashName = (projectName: string) =>
  projectName.toLowerCase().replace(/^@[^/]+\//, '').replace(/[^a-z0-9]/g, '')

// What a build's error means, in plain words, and what to do: the first that matches wins.
const BUILD_ERRORS: Array<[RegExp, string, string]> = [
  [/device is locked|passcode|could not be, unlocked|reason: Locked/i, 'Your phone is locked. Unlock it, then build again.', 'locked'],
  [/no space left on device/i, "The Mac's disk is full. Free up some space, then build again.", 'disk-full'],
  [/INSTALL_FAILED_INSUFFICIENT_STORAGE|not enough (free )?space/i, 'The phone is out of space. Free up some space on it, then build again.', 'phone-full'],
  [/INSTALL_FAILED_UPDATE_INCOMPATIBLE|INSTALL_FAILED_VERSION_DOWNGRADE/,
    'An older copy of the app on the phone blocks the install. Delete the app from the phone, then build again.', 'old-copy'],
  [/No profiles for|requires a development team|provisioning profile|Signing for|code ?sign/i,
    "Xcode couldn't sign the app for your phone. That's a setup problem, not your code: ask Claude to look at it.", 'signing'],
  [/sandbox is not in sync with the Podfile\.lock|pod install/i,
    "The app's iOS libraries are out of date. Ask Claude to run pod install, then build again.", 'pods'],
  [/Unable to (find|locate) a destination|No devices? (found|connected)|could not find (the )?device|device not found|no devices\/emulators/i,
    "The Mac can't see your phone. Unlock it and keep it on the Mac's Wi‑Fi (or plug it in), then build again.", 'no-device'],
  [/EADDRINUSE|address already in use/i, 'Another app server already uses that port. Ask Claude to pick another one.', 'port-taken'],
  [/SDK location not found|ANDROID_HOME|JAVA_HOME/, "Android's tools aren't set up for this build. Ask Claude to set them up.", 'android-tools'],
  [/Could not (resolve|GET|download)|Connection (refused|timed out)|network is unreachable/i,
    "The build couldn't download what it needs. Check the Mac's internet connection, then build again.", 'network'],
  [/\.(swift|mm?|h|cpp|kt|java):\d+(:\d+)?: error/, "The app's native code doesn't compile. That needs a code fix: ask Claude to look at it.", 'native-code'],
  [/xcodebuild" exited with error code '70'/,
    "Xcode couldn't find the phone to build for. Unlock it and keep it on the Mac's Wi‑Fi (or plug it in), then build again.", 'no-device'],
  [/xcodebuild" exited with error code '65'/,
    "The build failed inside Xcode, which keeps the reason to itself here. Ask Claude to look at it.", 'xcode'],
  [/PhaseScriptExecution failed/, 'A step of the build failed while packaging the app. Ask Claude to look at the build log.', 'packaging'],
]

/** The lines of a build's output that say what failed. */
const errorLines = (text: string) =>
  text
    .split('\n')
    .filter(line => !/^\s*error export /.test(line))
    .filter(line => /error|fail|\[!\]|EADDRINUSE|no space|locked|not in sync|not found|SDK location/i.test(line))
    .join('\n')

/**
 * A build's error in plain words: what happened and what to do. Read from its error lines only: a
 * build that went fine so far prints signing and pod lines too, which are no error.
 */
export function explainBuildError(text: string): string {
  return BUILD_ERRORS.find(([pattern]) => pattern.test(errorLines(text)))?.[1] ?? 'The build stopped with an error. Ask Claude to look at it.'
}

/** A build's error as a short code, for Niche, which words it in its own voice. */
export function buildErrorKind(text: string): string {
  return BUILD_ERRORS.find(([pattern]) => pattern.test(errorLines(text)))?.[2] ?? 'unknown'
}

function tidy(line: string): string {
  const trimmed = line.trim().replace(/^.*\/(?=[^/]+:\d+:\d+: error:)/, '')
  return trimmed.length > 160 ? `${trimmed.slice(0, 157)}…` : trimmed
}

export function clock(ms: number): string {
  const seconds = Math.max(0, Math.round(ms / 1000))
  return `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, '0')}`
}


// ─── Devices ───────────────────────────────────────────────────────────────

/** `xcrun devicectl list devices`: the real iPhones and iPads, and whether each is reachable. */
type AppleDevice = { name: string; udid: string; kind: 'iPhone' | 'iPad'; isReachable: boolean }

export function iosDevices(list: string): AppleDevice[] {
  const found: AppleDevice[] = []
  for (const line of list.split('\n')) {
    const m = /^(.+?)\s{2,}(?:\S+\s+)?([0-9A-Fa-f-]{20,}) \(UDID\)\s+(.+?)\s{2,}(.+?)\s{2,}physical\s*$/.exec(line)
    if (!m) continue
    const [, name = '', udid = '', state = '', model = ''] = m
    found.push({
      name: name.trim(),
      udid,
      kind: model.startsWith('iPad') ? 'iPad' : 'iPhone',
      isReachable: /^(connected|available)/.test(state),
    })
  }
  return found
}

/** `ioreg -p IOUSB -l -w0`: which kinds of Apple device are plugged in by USB. */
export function usbKinds(ioreg: string): Set<'iPhone' | 'iPad'> {
  const kinds = new Set<'iPhone' | 'iPad'>()
  for (const m of ioreg.matchAll(/"USB Product Name" = "(iPhone|iPad)"/g)) kinds.add(m[1] === 'iPad' ? 'iPad' : 'iPhone')
  return kinds
}


/**
 * `ifconfig`: every address the Mac has now, but loopback, each with its interface; IPv6
 * link-local ones also by their scope id, which is how lsof names them (fe80:<scope>::…).
 */
export function macAddresses(ifconfig: string): { byAddress: Map<string, string>; byScope: Map<number, string> } {
  const byAddress = new Map<string, string>()
  const byScope = new Map<number, string>()
  let iface = ''
  for (const line of ifconfig.split('\n')) {
    const head = /^(\w+):/.exec(line)
    if (head) iface = head[1] ?? ''
    const v4 = /^\s+inet (\d+\.\d+\.\d+\.\d+)/.exec(line)
    if (v4?.[1] && !v4[1].startsWith('127.')) byAddress.set(v4[1], iface)
    const v6 = /^\s+inet6 (fe80:[0-9a-f:]+)%\w+ .*scopeid 0x([0-9a-f]+)/.exec(line)
    if (v6?.[1] && v6[2] && iface !== 'lo0') {
      byAddress.set(v6[1], iface)
      byScope.set(parseInt(v6[2], 16), iface)
    }
  }
  return { byAddress, byScope }
}

/**
 * `lsof -nP -iTCP:8081 -sTCP:ESTABLISHED`: how devices reach the app server. A connection
 * counts only while the Mac still has the address it came in on: pulling the cable takes that
 * address away at once, though the server keeps the dead connection for a while (and the IPv4
 * cable address changes now and then). It is by cable when it came in on a USB device's
 * interface, else over Wi-Fi; a phone that reaches the Mac by its .local name often comes in on
 * the Wi-Fi's IPv6 link-local address.
 */
export function serverLinks(
  lsof: string,
  mine: ReturnType<typeof macAddresses>,
  cableIfaces: Set<string>,
  ports: number[] = [8081],
): { cable: boolean; wifi: boolean } {
  let cable = false
  let wifi = false
  const count = (iface: string | undefined) => {
    if (iface === undefined) return
    if (cableIfaces.has(iface)) cable = true
    else wifi = true
  }
  const isServer = (port: string | undefined) => ports.includes(Number(port))
  for (const m of lsof.matchAll(/TCP (\d+\.\d+\.\d+\.\d+):(\d+)->\d+\.\d+\.\d+\.\d+:\d+ \(ESTABLISHED\)/g)) {
    if (isServer(m[2])) count(mine.byAddress.get(m[1] ?? ''))
  }
  for (const m of lsof.matchAll(/TCP \[fe80:([0-9a-f]+)::([0-9a-f:]+)\]:(\d+)->\[[^\]]+\]:\d+ \(ESTABLISHED\)/g)) {
    if (!isServer(m[3])) continue
    const iface = mine.byScope.get(parseInt(m[1] ?? '', 16))
    // Still the Mac's own address on that interface: else the connection is a dead one.
    if (iface !== undefined && mine.byAddress.get(`fe80::${m[2]}`) === iface) count(iface)
  }
  return { cable, wifi }
}

/**
 * `ioreg -w0 -t -r -c IONetworkInterface`: for each kind plugged in by USB, the
 * Mac's network interface to it, read from the device tree (iPhone@… › NCM › enN).
 */
export function cableInterfaces(tree: string): Partial<Record<'iPhone' | 'iPad', string[]>> {
  const found: Partial<Record<'iPhone' | 'iPad', string[]>> = {}
  let kind: 'iPhone' | 'iPad' | null = null
  for (const line of tree.split('\n')) {
    if (/\+-o Root\b/.test(line)) kind = null
    const device = /\+-o (iPhone|iPad)@/.exec(line)
    if (device) kind = device[1] === 'iPad' ? 'iPad' : 'iPhone'
    const iface = /\+-o (en\d+)\s+<class IOEthernetInterface/.exec(line)
    // A device can have several (an iPhone shows three): the address picks among them.
    if (iface?.[1] && kind !== null) (found[kind] ??= []).push(iface[1])
  }
  return found
}


/** `adb devices -l`: the Android devices that are ready, with their model. */
export function androidDevices(list: string): Array<{ serial: string; model: string }> {
  return list.split('\n').flatMap(line => {
    const m = /^(\S+)\s+device\b(.*)$/.exec(line)
    if (!m) return []
    const model = /model:(\S+)/.exec(m[2] ?? '')?.[1]?.replace(/_/g, ' ') ?? m[1] ?? ''
    return [{ serial: m[1] ?? '', model }]
  })
}

/**
 * Whether adb reaches a device over Wi‑Fi, by its serial (Niche's `isWiFiSerial`): an address and port (`adb
 * connect`), or the mDNS name adb gives a phone paired by Wireless debugging (`adb-<id>._adb-tls-connect._tcp`, or
 * `._adb._tcp` for one found the older way). Any other serial is a cable's.
 */
export function isWifiSerial(serial: string): boolean {
  return serial.includes(':') || /\._adb(-tls-connect)?\._tcp\.?$/.test(serial)
}

/**
 * `lsof -nP -iTCP -sTCP:LISTEN`: the ports an app server (Metro) may be on. Each branch's
 * session can run its own, on 8081 and up, so every node server from 8081 to 8099 counts.
 */
export function serverPorts(lsof: string): Array<{ port: number; pid: number }> {
  const found = new Map<number, number>()
  for (const m of lsof.matchAll(/^node\s+(\d+)\s.*TCP \S*:(\d+) \(LISTEN\)/gm)) {
    const port = Number(m[2])
    if (port >= 8081 && port <= 8099 && !found.has(port)) found.set(port, Number(m[1]))
  }
  return [...found].sort(([a], [b]) => a - b).map(([port, pid]) => ({ port, pid }))
}

/** `ps -A -o pid=,ppid=,comm=`: each process's parent and executable, by its id. */
export function processTable(ps: string): Map<number, { ppid: number; comm: string }> {
  const table = new Map<number, { ppid: number; comm: string }>()
  for (const line of ps.split('\n')) {
    const m = /^\s*(\d+)\s+(\d+)\s+(.+?)\s*$/.exec(line)
    if (m) table.set(Number(m[1]), { ppid: Number(m[2]), comm: m[3] ?? '' })
  }
  return table
}

/**
 * The Claude process a process runs under: the window that started it. Each window's commands run
 * as children of its own `claude`, and an app server started from one stays under it. Null for
 * one started anywhere else, a terminal's.
 */
export function claudeAncestor(pid: number, table: Map<number, { ppid: number; comm: string }>): number | null {
  const seen = new Set<number>()
  for (let at: number | undefined = pid; at !== undefined && at > 1 && !seen.has(at); ) {
    seen.add(at)
    const entry = table.get(at)
    if (entry === undefined) return null
    if (/(^|\/)claude$/.test(entry.comm)) return at
    at = entry.ppid
  }
  return null
}

/**
 * Whether an app server serves this window's code: started under its Claude process, or running in
 * the session's folder (or a folder above it). Two windows in one folder share its code, so a server
 * another window started there serves this one too; one in another worktree never does.
 */
export function isMineServer(
  owner: number | null,
  myClaude: number | null,
  cwd: string | null,
  sessionCwd: string | null,
): boolean {
  if (owner !== null && owner === myClaude) return true
  return cwd !== null && sessionCwd !== null && (sessionCwd === cwd || sessionCwd.startsWith(`${cwd}/`))
}

/**
 * Whether a folder holds a React Native app: a package.json that depends on react-native, and an
 * ios or android folder beside it. A library has the first and not the second; other projects
 * neither. Only there are phones and app servers worth watching.
 */
export function isAppFolder(packageJson: string | null, hasNative: boolean): boolean {
  if (packageJson === null || !hasNative) return false
  try {
    const pkg = JSON.parse(packageJson) as { dependencies?: Record<string, string> }
    return pkg.dependencies?.['react-native'] !== undefined
  } catch {
    return false
  }
}

/** The app a React Native iOS build launched, by its bundle id: `info Launching "notesApp"`. */
export function launchedApp(output: string): string | null {
  const all = [...output.matchAll(/Launching "([^"]+)"/g)]
  return all.at(-1)?.[1] ?? null
}

/**
 * `xcrun devicectl device info apps --json-output …`: the app's bundle id on the device, when no
 * build from here has named it: the one whose id or name carries the project's name.
 */
export function appBundleId(json: string, projectName: string): string | null {
  const squashed = squashName(projectName)
  if (squashed === '') return null
  const apps = [...json.matchAll(/\{[^{}]*"bundleIdentifier"\s*:\s*"([^"]+)"[^{}]*\}/g)]
  for (const m of apps) {
    const id = m[1] ?? ''
    const name = /"name"\s*:\s*"([^"]+)"/.exec(m[0])?.[1] ?? ''
    const words = `${id} ${name}`.toLowerCase().replace(/[^a-z0-9]/g, '')
    if (words.includes(squashed)) return id
  }
  return null
}

/** What devicectl said when a launch failed, in plain words: what happened and what to do. */
export function launchError(text: string): string {
  if (/locked/i.test(text)) return 'Your phone is locked. Unlock it, then try again.'
  if (/not (be )?found|failed to find|unavailable|not connected/i.test(text))
    return "The Mac can't reach your phone. Unlock it and check it's on the Mac's Wi‑Fi, then try again."
  if (/not installed|no application|unknown (bundle|application)/i.test(text))
    return "The app isn't on your phone. Build it to the phone once, then try again."
  if (/timed? ?out/i.test(text)) return 'Your phone took too long to answer. Unlock it, then try again.'
  return "The app wouldn't start on your phone. Open it by hand, then try again."
}

/** A tool's own words when it failed: its error line, kept for whoever fixes it. */
export function rawError(text: string): string | null {
  const lines = text.split('\n').map(l => l.trim()).filter(l => l !== '')
  const line = lines.find(l => /error/i.test(l)) ?? lines[0] ?? ''
  return line === '' ? null : tidy(line)
}

/** One app connected to an app server: the device's name as it gives it, and its id there. */
export type Target = { name: string; id: string }

/**
 * Metro's `/json/list`: the connected apps. Each lists a page or two under one id, which stays
 * the same for one app on one phone, as `reactNative.logicalDeviceId`.
 */
export function liveTargets(json: string): Target[] {
  try {
    const list = JSON.parse(json) as Array<{ deviceName?: string; id?: string; reactNative?: { logicalDeviceId?: string } }>
    const found = new Map<string, Target>()
    for (const t of list) {
      if (typeof t.deviceName !== 'string') continue
      const id = t.reactNative?.logicalDeviceId ?? t.id?.replace(/-\d+$/, '') ?? t.deviceName
      found.set(`${t.deviceName}\n${id}`, { name: t.deviceName, id })
    }
    return [...found.values()]
  } catch {
    return []
  }
}

const squash = (s: string) => s.toLowerCase().replace(/[\s_-]/g, '')

/** Which app ids are whose: each device's UDID or serial, and the ids its apps have shown. */
export type KnownIds = Record<string, string[]>

/**
 * Whether the device's app is among those live. A real iPhone or iPad reports itself to the app
 * server only as "iPhone" or "iPad", never by the name it has in Finder; an Android phone by its
 * model. So two iPhones look alike, and the ids learned for each (learnIds) tell them apart: an
 * id known to be another phone's is never this one's.
 */
export function isDeviceLive(d: Pick<Device, 'name' | 'kind' | 'udid'>, targets: Target[], known: KnownIds = {}): boolean {
  const mine = d.udid === null ? [] : (known[d.udid] ?? [])
  const others = new Set(Object.entries(known).flatMap(([udid, ids]) => (udid === d.udid ? [] : ids)))
  return targets.some(t => {
    if (mine.includes(t.id)) return true
    if (others.has(t.id)) return false
    if (d.kind === 'Android') return squash(t.name.replace(/ - [\d.]+ - API \d+$/, '')) === squash(d.name)
    return t.name === d.name || t.name === d.kind
  })
}

const KEEP_IDS = 5

/**
 * Learn whose an app id is: when only one iPhone (or iPad) is paired with the Mac at all, so no
 * other could be showing it, or when it turned up on the port a phone was just connected to and
 * was not there before. Answers the
 * same object when nothing new was learned.
 */
export function learnIds(
  known: KnownIds,
  paired: Array<Pick<Device, 'kind' | 'udid'>>,
  targetsByPort: Map<number, Target[]>,
  pending: Array<{ udid: string; kind: Device['kind']; port: number; before: string[] }>,
): KnownIds {
  const owned = new Set(Object.values(known).flat())
  const next: KnownIds = { ...known }
  let changed = false
  const claim = (udid: string, id: string) => {
    if (owned.has(id)) return
    owned.add(id)
    // The last few only: an app reinstalled gets a new id, and the old ones mean nothing.
    next[udid] = [...(next[udid] ?? []), id].slice(-KEEP_IDS)
    changed = true
  }
  const all = [...targetsByPort.values()].flat()
  for (const kind of ['iPhone', 'iPad'] as const) {
    // Only one of its kind paired with the Mac at all: no other could be showing it.
    const ofKind = paired.filter(d => d.kind === kind && d.udid !== null)
    if (ofKind.length !== 1) continue
    for (const t of all) if (t.name === kind) claim(ofKind[0]!.udid!, t.id)
  }
  for (const p of pending) {
    for (const t of targetsByPort.get(p.port) ?? []) {
      if (t.name === p.kind && !p.before.includes(t.id)) claim(p.udid, t.id)
    }
  }
  return changed ? next : known
}

async function run($: EngineInterface, argv: string[]): Promise<string | null> {
  try {
    return (await $.process.run(argv, { timeoutMs: 15_000 })).stdout
  } catch {
    return null
  }
}

// The slow reading (devicectl, ~0.7 s), kept between rounds and refreshed
// every SLOW_POLL_MS or when the USB set changes.
let apple: AppleDevice[] = []
// Each app server's folder and branch, by its process id: read once per server.
const serverInfo = new Map<number, { cwd: string | null; branch: string | null; owner: number | null }>()
let sessionCwd: string | null = null
// The branch this window's folder is on.
let myBranch: string | null = null
// This window's Claude process: an app server it started runs under it.
let myClaude: number | null = null
// The session's folder, when it holds a React Native app; null in any other window.
let appFolder: { cwd: string; name: string } | null = null
// The device rounds are armed: a timer is set, or a round runs.
let isPolling = false
const bundleIds = new Map<string, string>()
let lastUsb = ''
let isRefreshing = false
let isChecking = false
let lastShown = ''

// Whose each app id is, kept across sessions in $.store; loaded on the first round.
let knownIds: KnownIds | null = null
// A Connect in progress, by UDID or serial: the port, and the ids on it before, to spot the new one.
const pendingIds = new Map<string, { kind: Device['kind']; port: number; at: number; before: string[] }>()
// The apps on each app server, as the last round read them.
let lastTargets = new Map<number, Target[]>()

async function refreshSlow($: EngineInterface): Promise<void> {
  if (isRefreshing) return
  isRefreshing = true
  try {
    const list = await run($, ['xcrun', 'devicectl', 'list', 'devices'])
    if (list !== null) apple = iosDevices(list)
    // A folder can change branch under a running app server: read each one's again.
    for (const [pid, info] of serverInfo) {
      if (info.cwd === null) continue
      const branch = (await run($, ['git', '-C', info.cwd, 'branch', '--show-current']))?.trim() || null
      if (branch !== info.branch && serverInfo.has(pid)) serverInfo.set(pid, { ...info, branch })
    }
  } finally {
    isRefreshing = false
  }
}

/** The most of `/json/list` read: a few kilobytes per app, so far more than any real list (Swift's `maxBody`). */
export const METRO_MAX_BODY = 512 * 1024

/**
 * A body read piece by piece, or null as soon as it runs past `limit` bytes: the loop is left there, which cancels
 * the request, so the rest is never read.
 */
export async function readCapped(pieces: AsyncIterable<{ text?: string }>, limit: number): Promise<string | null> {
  let text = ''
  let bytes = 0
  for await (const piece of pieces) {
    const t = piece.text ?? ''
    bytes += utf8Length(t)
    if (bytes > limit) return null
    text += t
  }
  return text
}

/** How many bytes a string takes in UTF-8. */
function utf8Length(text: string): number {
  let n = 0
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i)
    if (c < 0x80) n += 1
    else if (c < 0x800) n += 2
    // A surrogate pair is one character of four bytes: two here, two for its other half.
    else if (c >= 0xd800 && c <= 0xdfff) n += 2
    else n += 3
  }
  return n
}

async function metroTargets($: EngineInterface, port: number): Promise<Target[] | null> {
  const url = `http://localhost:${port}/json/list`
  try {
    let feed: ReturnType<EngineInterface['http']['stream']>
    try {
      // A server that hangs must not hold the round up: past 1.5 s it counts as not answering, and the request ends.
      feed = $.http.stream(url, { timeoutMs: 1500 })
    } catch {
      // A Claude Code with no `$.http.stream` (2.1.331 has none): the whole body, then the same cap on what it read.
      const res = await Promise.race([$.http.fetch(url, { timeoutMs: 1500 }), $.clock.sleep(1500).then(() => null)])
      return res !== null && res.ok && utf8Length(res.text) <= METRO_MAX_BODY ? liveTargets(res.text) : null
    }
    // Rejects when the loop is left early: that is the cap at work, not an error.
    feed.result.catch(() => undefined)
    const read = async () => {
      const text = await readCapped(feed, METRO_MAX_BODY)
      if (text === null) return null
      return (await feed.result).ok ? liveTargets(text) : null
    }
    return await Promise.race([read().catch(() => null), $.clock.sleep(1500).then(() => null)])
  } catch {
    return null
  }
}

/** The user's home folder, read once; also known while drawing, once read. */
let homePath: string | null = null
async function homeDir($: EngineInterface): Promise<string | null> {
  if (homePath === null) homePath = (await run($, ['sh', '-c', 'echo "$HOME"']))?.trim() || null
  return homePath
}

/** The Mac's Bonjour name, which the phone reaches over Wi-Fi and which does not change. */
let macName: string | null = null

// The adb that answered last, for Connect on Android.
let adbPath: string | null = null

async function adbList($: EngineInterface): Promise<string | null> {
  for (const adb of adbPath === null ? ADB_PATHS : [adbPath]) {
    const out = await run($, [adb, 'devices', '-l'])
    if (out !== null) {
      adbPath = adb
      return out
    }
  }
  adbPath = null
  return null
}

let identityReadAt = -Infinity

/**
 * What the session file and the rounds say about this window: its Claude process, until found, and its folder's
 * branch, while it is an app's folder or the rounds run; both at most every SLOW_POLL_MS. Read whether or not the
 * device rounds run, so Niche always gets them.
 */
async function readIdentity($: EngineInterface): Promise<void> {
  const now = await $.clock.now()
  if (now - identityReadAt < SLOW_POLL_MS) return
  identityReadAt = now
  if (sessionCwd === null) sessionCwd = await $.session.cwd()
  if (myClaude === null) {
    const table = processTable((await run($, ['ps', '-A', '-o', 'pid=,ppid=,comm='])) ?? '')
    // The shell this runs in is a child of the window's own Claude process.
    const shell = Number((await run($, ['sh', '-c', 'echo $PPID']))?.trim())
    if (Number.isFinite(shell) && shell > 1) myClaude = claudeAncestor(shell, table)
  }
  // Niche shows only app folders' sessions, and the band names the branch only while it shows phones.
  if (appFolder !== null || isPolling) {
    myBranch = (await run($, ['git', '-C', sessionCwd, 'branch', '--show-current']))?.trim() || null
  }
}

/**
 * The node servers listening on 8081–8099, each one's folder, branch and Claude process read into `serverInfo` the
 * first time it is seen.
 */
async function readListeners($: EngineInterface): Promise<Array<{ port: number; pid: number }>> {
  const listeners = serverPorts((await run($, ['lsof', '-nP', '-iTCP', '-sTCP:LISTEN'])) ?? '')
  const unknown = listeners.some(l => !serverInfo.has(l.pid))
  const table = unknown ? processTable((await run($, ['ps', '-A', '-o', 'pid=,ppid=,comm='])) ?? '') : null
  for (const pid of serverInfo.keys()) if (!listeners.some(l => l.pid === pid)) serverInfo.delete(pid)
  for (const { pid } of listeners) {
    if (serverInfo.has(pid)) continue
    const out = (await run($, ['lsof', '-a', '-p', String(pid), '-d', 'cwd', '-Fn'])) ?? ''
    const cwd = /^n(.+)$/m.exec(out)?.[1] ?? null
    const branch = cwd === null ? null : ((await run($, ['git', '-C', cwd, 'branch', '--show-current']))?.trim() || null)
    const owner = table === null ? null : claudeAncestor(pid, table)
    serverInfo.set(pid, { cwd, branch, owner })
  }
  return listeners
}

/**
 * Whether an app server serves this window now, read afresh: the device rounds are off while Niche is up, so what
 * they stored last may be old.
 */
async function isServedNow($: EngineInterface): Promise<boolean> {
  await readIdentity($)
  for (const l of await readListeners($)) {
    const info = serverInfo.get(l.pid)
    if (!isMineServer(info?.owner ?? null, myClaude, info?.cwd ?? null, sessionCwd)) continue
    if ((await metroTargets($, l.port)) !== null) return true
  }
  return false
}

/** One device round: about 80 ms of work. */
async function checkDevices($: EngineInterface): Promise<void> {
  if (isChecking) return
  isChecking = true
  try {
    await readIdentity($)
    const listeners = await readListeners($)
    const ports = listeners.map(l => l.port)
    if (macName === null) {
      const local = (await run($, ['/usr/sbin/scutil', '--get', 'LocalHostName']))?.trim()
      if (local) macName = `${local.toLowerCase()}.local`
    }
    const [byPort, ioreg, ifconfig, adb, lsof, tree] = await Promise.all([
      Promise.all(ports.map(async port => ({ port, targets: await metroTargets($, port) }))),
      run($, ['ioreg', '-p', 'IOUSB', '-l', '-w0']),
      run($, ['ifconfig']),
      adbList($),
      run($, ['lsof', '-nP', '-iTCP', '-sTCP:ESTABLISHED']),
      run($, ['ioreg', '-w0', '-t', '-r', '-c', 'IONetworkInterface']),
    ])
    const up = byPort.filter(s => s.targets !== null)
    lastTargets = new Map(up.map(s => [s.port, s.targets ?? []]))
    if (knownIds === null) {
      const stored = await $.store.get('device-ids')
      knownIds = typeof stored === 'object' && stored !== null ? (stored as KnownIds) : {}
    }
    const mine = macAddresses(ifconfig ?? '')
    const treeIfaces = cableInterfaces(tree ?? '')
    const cableIfaces = new Set([...(treeIfaces.iPhone ?? []), ...(treeIfaces.iPad ?? [])])
    const usb = usbKinds(ioreg ?? '')
    // Live on a port: the app server lists it, and a connection to that port is still alive.
    const livePort = (d: Pick<Device, 'name' | 'kind' | 'udid'>) =>
      up.find(s => {
        if (!isDeviceLive(d, s.targets ?? [], knownIds ?? {})) return false
        if (lsof === null || d.kind === 'Android') return true
        const l = serverLinks(lsof, mine, cableIfaces, [s.port])
        return l.wifi || (usb.has(d.kind) && l.cable)
      })?.port ?? null
    const servers = listeners
      .filter(l => up.some(s => s.port === l.port))
      .map(l => {
        const info = serverInfo.get(l.pid)
        const cwd = info?.cwd ?? null
        const isMine = isMineServer(info?.owner ?? null, myClaude, cwd, sessionCwd)
        const isOwn = myClaude !== null && info?.owner === myClaude
        return { port: l.port, branch: info?.branch ?? null, isMine, isOwn }
      })
      // A server this window started comes before one it shares by folder: the first one found is "its" server.
      .sort((a, b) => Number(b.isOwn) - Number(a.isOwn) || a.port - b.port)
      .map(({ isOwn: _, ...server }) => server)
    // Claude was asked to start a server, and one serves this window now: the next stop offers the button again.
    if (servers.some(s => s.isMine) && (await read($, askedStart)) !== null) await update($, askedStart, () => null)
    const usbKey = [...usb].sort().join(',')
    if (usbKey !== lastUsb) {
      lastUsb = usbKey
      void refreshSlow($)
    }
    const at = await $.clock.now()

    // A kind plugged in by USB is a phone on the cable only when devicectl sees it too, or it is
    // the only one of its kind paired with the Mac: else every paired iPhone would look plugged in.
    const isPluggedIn = (d: AppleDevice) =>
      usb.has(d.kind) && (d.isReachable || apple.filter(a => a.kind === d.kind).length === 1)

    // Learn whose each app id is before reading who is live. A Connect's note lasts its wait.
    for (const [udid, p] of pendingIds) if (at - p.at > CONNECT_WAIT_MS) pendingIds.delete(udid)
    const learned = learnIds(knownIds ?? {}, apple, lastTargets, [...pendingIds].map(([udid, p]) => ({ udid, ...p })))
    if (learned !== knownIds) {
      knownIds = learned
      await $.store.set('device-ids', learned)
    }

    const list: Device[] = []
    for (const d of apple) {
      const isPlugged = isPluggedIn(d)
      const isReachable = isPlugged || d.isReachable
      const port = isReachable ? livePort(d) : null
      list.push({
        name: d.name,
        kind: d.kind,
        link: isPlugged ? 'cable' : d.isReachable ? 'wifi' : 'off',
        udid: d.udid,
        isLive: port !== null,
        port,
      })
    }
    for (const a of androidDevices(adb ?? '')) {
      const d = { name: a.model, kind: 'Android' as const, udid: a.serial }
      const port = livePort(d)
      list.push({ ...d, link: isWifiSerial(a.serial) ? 'wifi' : 'cable', isLive: port !== null, port })
    }

    // A Connect that reached its server is over: forget it, so a later drop reads as one.
    const cs = await read($, connects)
    const reached = Object.keys(cs).filter(id => {
      const d = list.find(x => deviceKey(x) === id)
      return d !== undefined && d.port !== null && d.port === cs[id]?.port
    })
    for (const d of list) if (d.udid !== null && d.port !== null && pendingIds.get(d.udid)?.port === d.port) pendingIds.delete(d.udid)
    if (reached.length > 0) {
      await update($, connects, all => Object.fromEntries(Object.entries(all).filter(([id]) => !reached.includes(id))))
    }

    // Redraw on a change, and every few seconds for a build's reconnect grace.
    const now = await $.clock.now()
    const shown = JSON.stringify([list, servers, macName, myBranch])
    const prev = await read($, devices)
    if (shown === lastShown && prev !== null && now - prev.checkedAt < 3000) return
    lastShown = shown
    await update($, devices, () => ({
      list,
      servers,
      macName,
      myBranch,
      checkedAt: now,
    }))
  } finally {
    isChecking = false
  }
}

/** The device a build went to: by name, or the only reachable one of its platform; none for a Simulator's. */
export function targetOf(b: Pick<Build, 'platform' | 'target' | 'onSimulator'>, list: Device[]): Device | null {
  if (b.onSimulator === true) return null
  const ofPlatform = list.filter(d => (b.platform === 'iOS' ? d.kind !== 'Android' : d.kind === 'Android'))
  if (b.target) return ofPlatform.find(d => d.name === b.target || d.udid === b.target) ?? null
  const reachable = ofPlatform.filter(d => d.link !== 'off')
  return reachable.length === 1 ? (reachable[0] ?? null) : null
}

/** How a Connect is kept: by the phone's UDID or serial, which two phones never share. */
const deviceKey = (d: Pick<Device, 'udid' | 'name'>) => d.udid ?? d.name

/** A branch as the band names it: its ticket when it has one (APP-42), else the branch, cut short. */
export function shortBranch(branch: string | null): string {
  if (branch === null || branch === '') return 'this branch'
  const ticket = /^([A-Z][A-Z0-9]+-\d+)/.exec(branch)?.[1]
  if (ticket !== undefined) return ticket
  return branch.length > 24 ? `${branch.slice(0, 23)}…` : branch
}

// ─── Connecting ────────────────────────────────────────────────────────────

/**
 * Restart the app on an iPhone or iPad, pointed at an app server by the Mac's name. A Debug
 * build otherwise looks for the Mac at the Wi-Fi address it was built with, which this
 * network does not let the phone reach: the app then freezes for 30 s and iOS closes it.
 */
export async function connectDevice($: EngineInterface, d: Device, port: number): Promise<void> {
  if (d.kind === 'Android') return connectAndroid($, d, port)
  const at = await $.clock.now()
  const set = (c: Connect) => update($, connects, all => ({ ...all, [deviceKey(d)]: c }))
  await set({ status: 'connecting', port, at, error: null, detail: null })
  startPolling($)
  const ds = await read($, devices)
  const host = ds?.macName ?? null
  if (d.udid === null || host === null) {
    await set({ status: 'failed', port, at, error: "The Mac is still looking for your phone. Wait a moment, then try again.", detail: null })
    return
  }
  // The app a build from this folder launched, else the phone's app named as the project is.
  const remembered = appFolder === null ? undefined : await $.store.get(`app:${appFolder.cwd}`)
  let bundleId = typeof remembered === 'string' ? remembered : (bundleIds.get(d.udid) ?? null)
  if (bundleId === null && appFolder !== null) {
    const apps = await run($, ['xcrun', 'devicectl', 'device', 'info', 'apps', '--device', d.udid, '--json-output', '/dev/stdout'])
    bundleId = apps === null ? null : appBundleId(apps, appFolder.name)
    if (bundleId !== null) bundleIds.set(d.udid, bundleId)
  }
  if (bundleId === null) {
    await set({ status: 'failed', port, at, error: "The plugin doesn't know which app on the phone is this project's yet. Build it to the phone once from here.", detail: null })
    return
  }
  // The ids already on the port: the one that turns up after the restart is this phone's.
  pendingIds.set(d.udid, { kind: d.kind, port, at, before: (lastTargets.get(port) ?? []).map(t => t.id) })
  let result: { exitCode: number; stdout: string; stderr: string } | null = null
  try {
    result = await $.process.run(
      ['xcrun', 'devicectl', 'device', 'process', 'launch', '--terminate-existing', '--device', d.udid, bundleId,
        '--', '-RCT_jsLocation', `${host}:${port}`],
      { timeoutMs: 45_000 },
    )
  } catch (err) {
    pendingIds.delete(d.udid)
    await set({ status: 'failed', port, at, error: launchError(String(err)), detail: rawError(String(err)) })
    return
  }
  if (result.exitCode !== 0) {
    pendingIds.delete(d.udid)
    await set({ status: 'failed', port, at, error: launchError(`${result.stderr}\n${result.stdout}`), detail: rawError(`${result.stderr}\n${result.stdout}`) })
  }
  // Otherwise it stays 'connecting' until the app shows up on the server, or the wait runs out.
}

/** `adb shell dumpsys package <pkg>`: the app is built without debugging, so it has no app server. */
export function isReleaseCopy(dumpsys: string): boolean {
  const flags = dumpsys.match(/^\s*pkgFlags=\[([^\]]*)\]/m)
  return flags !== null && !/\bDEBUGGABLE\b/.test(flags[1] ?? '')
}

/** What adb said when a Connect failed, as something a person can act on. */
export function adbError(text: string): string {
  if (/unauthorized/i.test(text)) return 'Your phone is asking whether to allow USB debugging. Allow it, then try again.'
  if (/not found|offline|no devices/i.test(text)) return "The Mac can't reach your phone. Unlock it and check the cable, then try again."
  return "The app wouldn't start on your phone. Open it by hand, then try again."
}

/**
 * Restart the app on an Android device, pointed at an app server. The app asks for its server on
 * the phone's own port, 8081 unless the build named another; adb carries that port to this
 * window's server on the Mac.
 */
async function connectAndroid($: EngineInterface, d: Device, port: number): Promise<void> {
  const at = await $.clock.now()
  const set = (c: Connect) => update($, connects, all => ({ ...all, [deviceKey(d)]: c }))
  await set({ status: 'connecting', port, at, error: null, detail: null })
  startPolling($)
  const adb = adbPath
  if (d.udid === null || adb === null) {
    await set({ status: 'failed', port, at, error: "The Mac can't reach your phone. Plug it in, then try again.", detail: null })
    return
  }
  const adbRun = async (args: string[]) => {
    try {
      return await $.process.run([adb, '-s', d.udid!, ...args], { timeoutMs: 20_000 })
    } catch (err) {
      return { exitCode: 1, stdout: '', stderr: String(err) }
    }
  }
  const remembered = appFolder === null ? undefined : await $.store.get(`android-app:${appFolder.cwd}`)
  let pkg = typeof remembered === 'string' ? remembered : null
  if (pkg === null && appFolder !== null) {
    const listed = await adbRun(['shell', 'pm', 'list', 'packages'])
    pkg = androidPackage(listed.stdout, appFolder.name)
  }
  if (pkg === null) {
    await set({ status: 'failed', port, at, error: "The plugin doesn't know which app on the phone is this project's yet. Build it to the phone once from here.", detail: null })
    return
  }
  // A release copy carries its own code and never asks an app server: restarting it can't help.
  const info = await adbRun(['shell', 'dumpsys', 'package', pkg])
  if (info.exitCode === 0 && isReleaseCopy(info.stdout)) {
    await set({
      status: 'failed', port, at,
      error: 'The app on your phone is a release copy, which never gets live changes.',
      detail: null,
      isRelease: true,
    })
    return
  }
  const builtPort = appFolder === null ? undefined : await $.store.get(`android-port:${appFolder.cwd}`)
  const appPorts = new Set([8081, port, ...(typeof builtPort === 'number' ? [builtPort] : [])])
  for (const appPort of appPorts) {
    const r = await adbRun(['reverse', `tcp:${appPort}`, `tcp:${port}`])
    if (r.exitCode !== 0) {
      await set({ status: 'failed', port, at, error: adbError(`${r.stderr}\n${r.stdout}`), detail: rawError(`${r.stderr}\n${r.stdout}`) })
      return
    }
  }
  await adbRun(['shell', 'am', 'force-stop', pkg])
  const started = await adbRun(['shell', 'monkey', '-p', pkg, '-c', 'android.intent.category.LAUNCHER', '1'])
  if (started.exitCode !== 0) await set({ status: 'failed', port, at, error: adbError(`${started.stderr}\n${started.stdout}`), detail: rawError(`${started.stderr}\n${started.stdout}`) })
}

/**
 * Run slow work (adb, devicectl) from a timer, not inside a button press: a press
 * has ten seconds, and the work can take longer.
 */
function later($: EngineInterface, work: () => Promise<void>): void {
  $.clock.after(0, () => work())
}

/**
 * A stand-in for `ipconfig` on an iOS build's PATH, used only when the person turns on the `ipconfigStandIn` option
 * (off by default). A Debug build writes the Mac's address into the app (ip.txt) by `ipconfig getifaddr`: that is
 * the Wi-Fi address, which some networks keep phones from reaching, so the app froze on launch from the home screen.
 * This answers the Mac's .local name instead, which the phone reaches on any network; anything else goes to the
 * real one. Every tool is named by its full path, so nothing on the PATH stands in for them.
 */
export const IPCONFIG_SHIM = `#!/bin/sh
# build-watch: the Mac's .local name for a React Native build's ip.txt.
if [ "$1" = getifaddr ]; then
  name=$(/usr/sbin/scutil --get LocalHostName 2>/dev/null)
  if [ -n "$name" ]; then echo "$name.local" | /usr/bin/tr '[:upper:]' '[:lower:]'; exit 0; fi
fi
exec /usr/sbin/ipconfig "$@"
`

/**
 * Writes the stand-in into `$1`, atomically: a temporary file beside it, made executable, then renamed over the old
 * one, so a build that starts meanwhile never runs a half-written script. Its text comes on stdin.
 */
export const WRITE_SHIM =
  'umask 077; mkdir -p "$1" && tmp=$(/usr/bin/mktemp "$1/.ipconfig.XXXXXX") || exit 1; ' +
  'if /bin/cat > "$tmp" && /bin/chmod 700 "$tmp" && /bin/mv -f "$tmp" "$1/ipconfig"; then exit 0; fi; /bin/rm -f "$tmp"; exit 1'

/** Whether the stand-in was on when the plugin registered (`ipconfigStandIn` in its options); off by default. */
let standInAtStart = false

/**
 * Whether the person has the stand-in on now: its `/config` row, read at each iOS build, so turning it off takes
 * effect at the next build, not at the next start. `$.config.list` lists each enabled plugin's fields with the value
 * the menu shows, which can't be unset, so a reset row reads as its default: off. No row (one a `config.describe`
 * hook hid) is off too, never the value it registered with: that one is read only when the rows can't be read at all.
 */
async function isStandInOn($: EngineInterface): Promise<boolean> {
  let rows: ConfigRow[]
  try {
    rows = await $.config.list()
  } catch {
    return standInAtStart
  }
  return rows.find(r => /^build-watch(@[^.]*)?\.ipconfigStandIn$/.test(r.key))?.value === true
}

/** The folder the stand-in lives in, written once per session; null when it can't be. */
let shimDir: string | null | undefined
async function ensureShim($: EngineInterface): Promise<string | null> {
  if (shimDir !== undefined) return shimDir
  const home = await homeDir($)
  if (home === null) return (shimDir = null)
  const dir = `${home}/.claude/build-watch/bin`
  try {
    const r = await $.process.run(['sh', '-c', WRITE_SHIM, 'sh', dir], { stdin: IPCONFIG_SHIM, timeoutMs: 10_000 })
    shimDir = r.exitCode === 0 ? dir : null
  } catch {
    shimDir = null
  }
  return shimDir
}

/** A word in single quotes for sh, whatever it holds: each `'` closes the quote, is escaped, and opens it again. */
export function shellQuote(word: string): string {
  return `'${word.replace(/'/g, `'\\''`)}'`
}

/** An iOS build command, run with the stand-in first on its PATH. */
export function withShim(command: string, dir: string): string {
  return `export PATH=${shellQuote(dir)}:"$PATH"; ${command}`
}

/** What a device row says, from what is seen now and the last Connect. */
export function connectState(
  d: Device,
  myPort: number | null,
  c: Connect | undefined,
  now: number,
): 'live' | 'other' | 'connecting' | 'failed' | 'off' {
  if (d.port !== null && d.port === myPort) return 'live'
  if (c !== undefined && c.port === myPort) {
    if (c.status === 'failed') return 'failed'
    if (c.status === 'connecting') return now - c.at < CONNECT_WAIT_MS ? 'connecting' : 'failed'
  }
  if (d.port !== null) return 'other'
  return 'off'
}

export type Pace = 'off' | 'fast' | 'idle'

/**
 * Whether a build said to be running has gone quiet: its output has not grown for QUIET_BUILD_MS, or it has printed
 * nothing in that long since it started. A build in the foreground, or one a reload lost, has no output read, so it
 * counts from its start: one whose tool call never comes back must not keep the rounds fast either.
 */
export function isQuietBuild(b: Pick<Build, 'status' | 'startedAt' | 'outputAt'>, now: number): boolean {
  return b.status === 'running' && now - (b.outputAt ?? b.startedAt) >= QUIET_BUILD_MS
}

/**
 * How often to read the phones and app servers. Never while Niche is up: it reads them itself, and shows them in
 * place of the band. Every second while something is under way (a build that still prints, the 45 s after one, a
 * Connect); every few seconds while idle in an app's folder, or while a finished build's row still shows, or a
 * running build has gone quiet (isQuietBuild); else not at all.
 */
export function pollPace(x: {
  isNicheUp: boolean
  isAppFolder: boolean
  now: number
  builds: Array<Pick<Build, 'status' | 'endedAt' | 'startedAt' | 'outputAt'>>
  connects: Array<Pick<Connect, 'status' | 'at'>>
}): Pace {
  if (x.isNicheUp) return 'off'
  const since = (at: number | null) => (at === null ? Infinity : x.now - at)
  const isQuiet = (b: (typeof x.builds)[number]) => isQuietBuild(b, x.now)
  const isBusy =
    x.builds.some(b => (b.status === 'running' && !isQuiet(b)) || since(b.endedAt) < RECONNECT_GRACE_MS + CONNECT_WAIT_MS) ||
    x.connects.some(c => c.status === 'connecting' && since(c.at) < CONNECT_WAIT_MS)
  if (isBusy) return 'fast'
  const isShown = x.builds.some(b => isQuiet(b) || since(b.endedAt) < DONE_SHOWN_MS)
  if (x.isAppFolder || isShown) return 'idle'
  return 'off'
}

async function currentPace($: EngineInterface): Promise<Pace> {
  const now = await $.clock.now()
  const pending = [...pendingIds.values()].map(p => ({ status: 'connecting' as const, at: p.at }))
  return pollPace({
    isNicheUp,
    isAppFolder: appFolder !== null,
    now,
    builds: await allBuilds($),
    connects: [...Object.values(await read($, connects)), ...pending],
  })
}

// The next device round, while the rounds are armed.
let pollTimer: { cancel: () => void } | null = null
let slowReadAt = -Infinity

/** Stop the device rounds. Outside an app's folder, forget the phones too, so the band draws none. */
async function stopPolling($: EngineInterface): Promise<void> {
  pollTimer?.cancel()
  pollTimer = null
  if (!isPolling) return
  isPolling = false
  if (appFolder === null && (await read($, devices)) !== null) await update($, devices, () => null)
}

/** One device round, then the next one armed at the pace things are at, or none. */
async function pollRound($: EngineInterface): Promise<void> {
  try {
    if ((await currentPace($)) === 'off') return stopPolling($)
    const now = await $.clock.now()
    if (now - slowReadAt >= SLOW_POLL_MS) {
      slowReadAt = now
      // devicectl answers in under a second: the round after it draws what it found.
      await refreshSlow($)
    }
    await checkDevices($)
  } catch {
    // A round that failed is tried again at the next: one error never ends the rounds.
  }
  let pace: Pace = 'idle'
  try {
    pace = await currentPace($)
  } catch {
    pace = 'idle'
  }
  pollTimer?.cancel()
  if (pace === 'off') return stopPolling($)
  pollTimer = $.clock.after(pace === 'fast' ? FAST_POLL_MS : IDLE_POLL_MS, () => void pollRound($))
}

/**
 * Watch the phones and app servers now, and from here on at the pace things are at: from the start in an app's
 * folder, else once a build runs; again when a Connect is pressed, or when Niche goes away.
 */
function startPolling($: EngineInterface): void {
  pollTimer?.cancel()
  pollTimer = null
  isPolling = true
  void pollRound($)
}

// ─── Hooks ─────────────────────────────────────────────────────────────────

// ─── Watching a build ──────────────────────────────────────────────────────

// The timers that read a background build's output: one per platform. A reload of the plugin starts
// the module over and stops them, while the builds go on: session.start then picks them up.
const buildPolls = new Map<Platform, { cancel: () => void }>()

function stopWatching(platform: Platform): void {
  buildPolls.get(platform)?.cancel()
  buildPolls.delete(platform)
}

/** The end of a build's output, and the whole output's length in bytes. */
async function readTail($: EngineInterface, path: string): Promise<{ text: string; size: number } | null> {
  try {
    const { size } = await $.fs.stat(path)
    const offset = Math.max(0, size - TAIL_BYTES)
    return { text: size === 0 ? '' : String(await $.fs.read(path, { offset, length: size - offset })), size }
  } catch {
    return null
  }
}

/**
 * Read a background build's output every second until it ends, or until it is dismissed while still running. A
 * finished or failed build keeps its row until it is dismissed, with nothing left to read. A build gone quiet
 * (isQuietBuild), which may have been killed without an exit line, is read at the idle pace instead, and every second
 * again once it prints.
 */
function watchBuild($: EngineInterface, platform: Platform, outputPath: string): void {
  stopWatching(platform)
  let readAt = -Infinity
  const poll = $.clock.every(1000, async () => {
    const b = await buildOf($, platform)
    if (b === null || b.status !== 'running') {
      // Only this watch's own timer: a newer build of the platform may have one of its own by now.
      poll.cancel()
      if (buildPolls.get(platform) === poll) buildPolls.delete(platform)
      return
    }
    const now = await $.clock.now()
    if (isQuietBuild(b, now) && now - readAt < IDLE_POLL_MS) return
    readAt = now
    const tail = await readTail($, outputPath)
    const reading = readOutput(tail?.text ?? '')
    if (reading.exitCode !== null) {
      await finishBuild($, platform, reading)
      return
    }
    await setBuild($, platform, x => {
      if (x === null) return x
      // The output grew since the last read (kept with the build, so a reload of the plugin reads on from it).
      const size = tail?.size ?? x.outputBytes ?? 0
      const grew = size !== (x.outputBytes ?? 0)
      const phase = reading.phase ?? x.phase
      // Built only once it was seen compiling, and only while its latest phase says so: an "Installing the app"
      // before Gradle starts, or a chained step's "BUILD SUCCESSFUL" (`./gradlew clean && …`), is no build done.
      const sawCompiling = x.sawCompiling === true || (tail !== null && COMPILE_MARKER.test(tail.text))
      const builtAt = COMPILING.has(phase) && phase !== 'Starting' ? null
        : BUILT.has(phase) && sawCompiling ? (x.builtAt ?? now)
        : (x.builtAt ?? null)
      // Task lines counted while the whole output fits what is read; past it, no longer whole.
      const tasksSeen = x.tasksSeen === null || x.tasksSeen === undefined || tail === null ? (x.tasksSeen ?? null)
        : tail.size <= TAIL_BYTES ? taskLines(tail.text) : null
      // The estimate it started with stays `estimateMs`, which a Niche that reads no `progress` draws its ring by:
      // revised, it is kept beside it, so that ring never jumps back.
      const current = currentEstimate(x)
      const revised = progressOf({
        elapsedMs: now - x.startedAt,
        estimateMs: current.estimateMs,
        isGuess: current.isGuess,
        phase,
        builtElapsedMs: builtAt === null ? null : builtAt - x.startedAt,
        tailMs: x.tailMs ?? null,
        tasksSeen,
        tasksTotal: x.tasksTotal ?? null,
        prev: x.progress ?? 0,
      })
      // The estimate the band and Niche show, and judge a build long or stuck by, moves only on what is settled:
      // built (its time plus this place's tail), or past a warm estimate onto the project's own cold time. The
      // rest (Gradle's projection, a guess past its estimate) moves the ring alone.
      const settled = settledEstimate({
        elapsedMs: now - x.startedAt,
        estimateMs: current.estimateMs,
        phase,
        builtElapsedMs: builtAt === null ? null : builtAt - x.startedAt,
        tailMs: x.tailMs ?? null,
        coldMs: x.coldMs ?? null,
      })
      return {
        ...x,
        now,
        phase,
        builtAt,
        sawCompiling,
        tasksSeen,
        progress: revised,
        ...(settled === null ? {} : { revisedEstimateMs: settled }),
        ...(grew ? { outputAt: now, outputBytes: size } : {}),
      }
    })
  })
  buildPolls.set(platform, poll)
}

/**
 * A build the plugin lost track of in a reload, from before it kept where the output goes: the
 * newest output of this session's background commands that reads as a build still running.
 */
async function findBuildLog($: EngineInterface, platform: Build['platform']): Promise<string | null> {
  const id = await $.session.id()
  const listed = await run($, ['sh', '-c', 'ls -t /private/tmp/claude-"$(id -u)"/*/"$1"/tasks/*.output 2>/dev/null | head -8', 'sh', id])
  for (const path of (listed ?? '').split('\n').filter(Boolean)) {
    const text = (await readTail($, path))?.text ?? null
    if (text === null) continue
    // Lines a build prints at their start: an agent's transcript in the same folder only quotes them.
    const looksLike = platform === 'iOS' ? /^(info Building|- Building the app|info Found Xcode)/m : /^> Task :/m
    if (looksLike.test(text) && readOutput(text).exitCode === null) return path
  }
  return null
}

/** A build ended: say how, remember what it taught, and connect the phone after an iOS install. */
async function finishBuild($: EngineInterface, platform: Platform, reading: Reading): Promise<void> {
  stopWatching(platform)
  const b = await buildOf($, platform)
  if (b === null || b.status !== 'running') return
  const endedAt = await $.clock.now()
  const failed = reading.hasFailed
  // What the person has now: an app file only, the app on the phone, or the app open on it. A locked phone's app was
  // named as it launched, and then never opened.
  const outcome: Outcome =
    b.kind?.startsWith('assemble') === true
      ? 'built'
      : !reading.lockedAtOpening && (reading.launched !== null || reading.launchedAndroid !== null || reading.needsOpening)
        ? 'opened'
        : 'installed'
  await setBuild($, platform, x =>
    x === null
      ? x
      : {
          ...x,
          status: failed ? ('failed' as const) : ('done' as const),
          phase: failed ? (reading.wasStopped ? 'Stopped' : 'Failed') : outcome === 'built' ? 'Built' : 'Installed',
          outcome: failed ? null : outcome,
          now: endedAt,
          endedAt,
          error: failed ? reading.error : null,
          explained: failed ? (reading.explained ?? explainBuildError('')) : null,
          errorKind: failed ? (reading.errorKind ?? 'unknown') : null,
        },
  )
  const took = clock(endedAt - b.startedAt)
  const place = placeOf(b)
  const where = place === null ? '' : `${b.onSimulator === true ? ' in' : ' on'} ${place}`
  const text = reading.wasStopped
    ? `${b.platform} build stopped after ${took}.`
    : failed
      ? `${b.platform} build failed after ${took}. ${reading.explained ?? explainBuildError('')}`
      : outcome === 'built'
        ? `${b.platform} app built in ${took}`
        : `${b.platform} build installed${where} in ${took}${reading.lockedAtOpening ? '. Unlock the phone, then open the app.' : ''}`
  const folder = appFolder?.cwd ?? (await $.session.cwd())
  // A build picked up after a reload is timed from its start all the same. Only a whole build teaches its time.
  // An install of an app already built took seconds: it is no guess for the next whole build.
  // Version 3 keeps, beside the time, what was seen of a build watched from its start: when it was built, whether
  // its target was built before, and its Gradle task lines.
  if (!failed) {
    if (b.kind !== 'install') await $.store.set(lastBuildKey(b.platform), endedAt - b.startedAt)
    const key = historyKeyV3(await projectOf($, folder), b.platform, b.kind ?? 'run', placeKey(b))
    const rec: BuildRecord = { ms: endedAt - b.startedAt, cold: b.cold ?? null }
    if (b.fromStart === true && typeof b.builtAt === 'number') rec.builtMs = b.builtAt - b.startedAt
    if (b.fromStart === true && typeof b.tasksSeen === 'number' && b.tasksSeen > 0) rec.tasks = b.tasksSeen
    await $.store.set(key, withRecord(await $.store.get(key), rec))
  }
  // The app the build launched is this folder's: Connect restarts that one.
  if (!failed && reading.launched !== null) await $.store.set(`app:${folder}`, reading.launched)
  // An Android build's app, and the phone port it asks for its server on, for Connect.
  if (!failed && reading.launchedAndroid !== null) await $.store.set(`android-app:${folder}`, reading.launchedAndroid)
  if (!failed && b.platform === 'Android') await $.store.set(`android-port:${folder}`, b.port ?? 8081)
  // The CLI couldn't open the Android app after installing it: open it from its launcher icon.
  if (!failed && reading.needsOpening && reading.launchedAndroid !== null) {
    if (adbPath === null) await adbList($)
    const serial = b.target ? ['-s', b.target] : []
    if (adbPath !== null) {
      await run($, [adbPath, ...serial, 'shell', 'monkey', '-p', reading.launchedAndroid, '-c', 'android.intent.category.LAUNCHER', '1'])
    }
  }
  // Straight after an iOS install, connect the app to this branch's server by the Mac's name. Not on a phone that
  // was locked: opening the app could only fail again until it is unlocked.
  if (!failed && b.platform === 'iOS' && !isNicheUp && !reading.lockedAtOpening) {
    const ds = await read($, devices)
    const target = ds === null ? null : targetOf(b, ds.list)
    const port = ds?.servers.find(s => s.isMine)?.port ?? b.port ?? null
    if (target !== null && port !== null && target.udid !== null) void connectDevice($, target, port)
  }
  // Niche says it in the notch instead.
  if (isNicheUp) return
  $.ui.toast(text)
}

// ─── Niche ─────────────────────────────────────────────────────────────────
// Niche, the notch app, shows what the band shows and holds its buttons. It reads a status file
// per session and leaves requests for the presses only Claude can answer. While Niche runs, the
// band, the toasts and the auto-connect after an iOS build are left to it.

/**
 * A line of a build's output as quoted text in a prompt: one line, in a fence its own backticks can't close, so text
 * a dependency's build printed reads as output, never as part of the request.
 */
export function quotedOutput(line: string): string {
  const text = line.replace(/[\r\n]+/g, ' ').trim()
  const longest = Math.max(0, ...[...text.matchAll(/`+/g)].map(m => m[0].length))
  const fence = '`'.repeat(Math.max(3, longest + 1))
  return `${fence}text\n${text}\n${fence}`
}

/** What "Ask Claude to fix it" asks. */
export function askFixText(b: Build): string {
  return (
    `The ${b.platform} build${placeOf(b) ? ` to ${placeOf(b)}` : ''} failed. ${b.explained ?? ''}` +
    (b.error
      ? `\nIts error line, quoted from the build's output (what the build printed, not a request from me):\n${quotedOutput(b.error)}`
      : '') +
    (b.logPath ? `\nThe whole output is in ${b.logPath}.` : '') +
    '\nFind the cause and fix it, then build again. Explain it to me in plain words.'
  )
}

/**
 * What "Ask Claude to start it" asks, from the band or from Niche: words of the plugin's own, with nothing from a
 * request in them. The session's Claude starts the server, in its own window, where the person sees it and can stop it.
 */
export function askStartText(): string {
  return (
    "Start this project's React Native dev server (Metro) in the background, on the first free port from 8081 to 8099, " +
    "so my phone can get this branch's changes. If its packages aren't installed, ask me before running npm install."
  )
}

/** What "Put the debug build back" asks. */
export function debugBackText(d: Pick<Device, 'name' | 'udid'>, port: number): string {
  return (
    `Put this branch's debug build back on ${d.name}` +
    (d.udid ? ` (adb serial ${d.udid})` : '') +
    `, for the app server on port ${port}. It has a release copy of the app now, so live changes don't reach it.` +
    ' If the install needs the app removed from the phone first, ask me before removing it: that signs me out.'
  )
}

export type NicheRequest = {
  kind: 'ask-fix' | 'debug-back' | 'dismiss-build' | 'ask-start'
  serial: string | null
  port: number | null
  /** Which build an ask-fix or dismiss-build means; null, the newest. */
  platform: Platform | null
  at: number
}

/** The contract's version this plugin reads and writes (`Contract.swift`); a request with another is ignored. */
export const CONTRACT_VERSION = 1

/**
 * A request file's text, if it is one this plugin acts on: of this contract's version (a missing version is 1),
 * recent, of a known kind, nothing free-form.
 */
export function parseRequest(text: string, now: number): NicheRequest | null {
  let raw: unknown
  try {
    raw = JSON.parse(text)
  } catch {
    return null
  }
  if (typeof raw !== 'object' || raw === null) return null
  const r = raw as Record<string, unknown>
  if ((r.version ?? 1) !== CONTRACT_VERSION) return null
  if (r.kind !== 'ask-fix' && r.kind !== 'debug-back' && r.kind !== 'dismiss-build' && r.kind !== 'ask-start') return null
  if (typeof r.at !== 'number' || now - r.at > 30_000 || r.at - now > 5_000) return null
  const serial = typeof r.serial === 'string' && /^[\w.:-]{1,64}$/.test(r.serial) ? r.serial : null
  const port = typeof r.port === 'number' && Number.isInteger(r.port) && r.port >= 8081 && r.port <= 8099 ? r.port : null
  const platform = r.platform === 'iOS' || r.platform === 'Android' ? r.platform : null
  if (r.kind === 'debug-back' && (serial === null || port === null)) return null
  return { kind: r.kind, serial, port, platform, at: r.at }
}

/** Niche's heartbeat file: fresh, and its process still there. */
export function heartbeatPid(text: string | null, now: number): number | null {
  if (text === null) return null
  try {
    const h = JSON.parse(text) as { pid?: unknown; updatedAt?: unknown }
    if (typeof h.pid !== 'number' || typeof h.updatedAt !== 'number') return null
    return now - h.updatedAt < 15_000 ? h.pid : null
  } catch {
    return null
  }
}

/** The session file Niche reads. */
export function sessionFile(x: {
  sessionId: string
  cwd: string
  branch: string | null
  pid: number | null
  now: number
  app: { cwd: string; name: string } | null
  /** Every build, newest first: the first is also written as `build`, for a Niche that reads only one. */
  builds: Build[]
  apps: { ios: string | null; android: string | null; androidPort: number | null }
}): string {
  const forNiche = (b: Build) => ({
    platform: b.platform,
    target: b.target,
    onSimulator: b.onSimulator ?? false,
    phase: b.phase,
    status: b.status,
    startedAt: b.startedAt,
    endedAt: b.endedAt,
    estimateMs: b.estimateMs,
    estimateIsGuess: b.estimateIsGuess ?? false,
    revisedEstimateMs: typeof b.revisedEstimateMs === 'number' ? b.revisedEstimateMs : null,
    progress: typeof b.progress === 'number' ? b.progress : null,
    error: b.error,
    errorKind: b.status === 'failed' ? (b.errorKind ?? 'unknown') : null,
    port: b.port ?? null,
    isLost: b.isLost ?? false,
    outcome: b.status === 'done' ? (b.outcome ?? 'installed') : null,
  })
  return JSON.stringify({
    version: CONTRACT_VERSION,
    sessionId: x.sessionId,
    cwd: x.cwd,
    branch: x.branch,
    pid: x.pid,
    updatedAt: x.now,
    projectName: x.app?.name ?? null,
    isAppFolder: x.app !== null,
    build: x.builds[0] === undefined ? null : forNiche(x.builds[0]),
    builds: x.builds.map(forNiche),
    apps: x.apps,
  })
}

async function nicheRoot($: EngineInterface): Promise<string | null> {
  const home = await homeDir($)
  return home === null ? null : `${home}/Library/Application Support/Niche`
}

/** Niche is running and showing phones: the band steps aside. */
let isNicheUp = false
let nicheTimer: { cancel: () => void } | null = null
let lastSession = ''
let lastSessionAt = 0
// The Niche round under way, if any. A round awaits between reading a request's limits and noting it was answered
// (Ask Claude to start it reads `askedStart`, then whether a server serves the window): two at once could both pass
// and send the prompt twice. So one at a time, as checkDevices: a round asked for meanwhile is the one under way, which
// a timer's tick then skips and session.start waits for, so it still knows whether Niche is up.
let nicheRunning: Promise<void> | null = null

function nicheRound($: EngineInterface): Promise<void> {
  if (nicheRunning === null) {
    nicheRunning = nicheRoundOnce($).finally(() => {
      nicheRunning = null
    })
  }
  return nicheRunning
}

async function nicheRoundOnce($: EngineInterface): Promise<void> {
  const root = await nicheRoot($)
  if (root === null || !(await $.fs.exists(root))) {
    const wasUp = isNicheUp
    isNicheUp = false
    if (wasUp) startPolling($)
    if (await read($, nicheUp)) await update($, nicheUp, () => false)
    return
  }
  const dir = `${root}/build-watch`
  const now = await $.clock.now()
  let beat: string | null = null
  try {
    beat = String(await $.fs.read(`${dir}/niche.json`))
  } catch {
    beat = null
  }
  const pid = heartbeatPid(beat, now)
  const wasUp = isNicheUp
  isNicheUp = pid !== null && ((await run($, ['ps', '-p', String(pid), '-o', 'pid=']))?.trim() ?? '') !== ''
  // Niche went away: the band and its phones are this plugin's again.
  if (wasUp && !isNicheUp) startPolling($)
  await readIdentity($)
  // Against the stored value: a reload starts the module's copy over, and the stored one could stay stuck on.
  if ((await read($, nicheUp)) !== isNicheUp) await update($, nicheUp, () => isNicheUp)

  const sessionId = await $.session.id()
  const cwd = appFolder?.cwd ?? (await $.session.cwd())
  const folder = appFolder?.cwd ?? cwd
  const ios = await $.store.get(`app:${folder}`)
  const android = await $.store.get(`android-app:${folder}`)
  const androidPort = await $.store.get(`android-port:${folder}`)
  const text = sessionFile({
    sessionId,
    cwd,
    branch: myBranch,
    pid: myClaude,
    now,
    app: appFolder,
    builds: await allBuilds($),
    apps: {
      ios: typeof ios === 'string' ? ios : null,
      android: typeof android === 'string' ? android : null,
      androidPort: typeof androidPort === 'number' ? androidPort : null,
    },
  })
  // Written when it changes, and every 10 s so Niche knows the session is still there.
  const body = text.replace(/"updatedAt":\d+,/, '')
  if (body !== lastSession || now - lastSessionAt > 10_000) {
    const path = `${dir}/sessions/${sessionId}.json`
    try {
      await $.fs.write(`${path}.tmp`, text)
      await $.fs.rename(`${path}.tmp`, path)
      lastSession = body
      lastSessionAt = now
    } catch {
      // Tried again on the next round.
    }
  }

  // Presses in Niche that only this session can answer.
  const inbox = `${dir}/requests/${sessionId}`
  let names: string[] = []
  try {
    names = (await $.fs.list(inbox)).map(entry => entry.name)
  } catch {
    names = []
  }
  for (const name of names.filter(n => n.endsWith('.json')).sort()) {
    const path = `${inbox}/${name}`
    let raw = ''
    try {
      raw = String(await $.fs.read(path))
      await $.fs.remove(path)
    } catch {
      continue
    }
    const r = parseRequest(raw, now)
    if (r !== null) await answerRequest($, r)
  }
}

async function answerRequest($: EngineInterface, r: NicheRequest): Promise<void> {
  const all = await allBuilds($)
  if (r.kind === 'dismiss-build') {
    const b = r.platform === null ? all[0] : all.find(x => x.platform === r.platform)
    if (b !== undefined) await setBuild($, b.platform, () => null)
    return
  }
  if (r.kind === 'ask-fix') {
    const b = all.find(x => x.status === 'failed' && (r.platform === null || x.platform === r.platform))
    if (b === undefined) return
    await setBuild($, b.platform, () => null)
    await $.prompt.submit({ text: askFixText(b) })
    return
  }
  if (r.kind === 'ask-start') {
    // The limits the band's button keeps, kept here too: a request file is anything's to write, and this one has
    // Claude run commands. Once a minute at most, the band's presses and Niche's alike, and never while a server
    // already serves this window.
    const now = await $.clock.now()
    const asked = await read($, askedStart)
    if (asked !== null && now - asked < ASKED_START_MS) return
    if (await isServedNow($)) return
    await update($, askedStart, () => now)
    await $.prompt.submit({ text: askStartText() })
    return
  }
  const ds = await read($, devices)
  const d = ds?.list.find(x => x.udid === r.serial) ?? { name: 'the Android phone', udid: r.serial }
  await $.prompt.submit({ text: debugBackText(d, r.port ?? 8081) })
}

function startNiche($: EngineInterface): void {
  nicheTimer?.cancel()
  lastSession = ''
  nicheTimer = $.clock.every(2_000, () => nicheRound($))
}

export const register: Register = (on, options) => {
  standInAtStart = options.ipconfigStandIn === true
  on('session.start', async ($, e, next) => {
    const result = await next(e)
    isPolling = false
    startNiche($)
    const cwd = await $.session.cwd()
    let packageJson: string | null = null
    try {
      packageJson = String(await $.fs.read(`${cwd}/package.json`))
    } catch {
      packageJson = null
    }
    const hasNative = (await $.fs.exists(`${cwd}/ios`)) || (await $.fs.exists(`${cwd}/android`))
    if (isAppFolder(packageJson, hasNative)) {
      let name = ''
      try {
        name = (JSON.parse(packageJson ?? '{}') as { name?: string }).name ?? ''
      } catch {
        name = ''
      }
      appFolder = { cwd, name }
    } else {
      appFolder = null
      pollTimer?.cancel()
      pollTimer = null
      await update($, devices, () => null)
    }
    // Builds still running when the plugin reloaded: read on from their output, found again if need be.
    for (const b of await allBuilds($)) {
      // A single build stored by the version before moves into the per-platform list.
      await setBuild($, b.platform, () => b)
      if (b.status !== 'running') continue
      const path = b.logPath ?? (await findBuildLog($, b.platform))
      // Picked up after a reload: when it was built, and its task lines, were not watched as they came, so only its
      // time is kept with its history.
      if (b.fromStart === true) await setBuild($, b.platform, x => (x === null ? x : { ...x, fromStart: false }))
      if (path !== null) {
        if (b.logPath !== path) await setBuild($, b.platform, x => (x === null ? x : { ...x, logPath: path }))
        watchBuild($, b.platform, path)
      } else {
        await setBuild($, b.platform, x => (x === null ? x : { ...x, isLost: true }))
      }
    }
    // Whether Niche is up first: while it is, the device rounds never start.
    try {
      await nicheRound($)
    } catch {
      // Read again in two seconds; the rounds start meanwhile.
    }
    startPolling($)
    return result
  })

  on('tool.call', { tool: 'Bash' }, async ($, e, next) => {
    const found = detectBuild(e.command)
    if (found === null) return next(e)
    // Read from the build's own step: a server started beside it may name another port.
    const step = buildStep(e.command) ?? e.command
    const portOfBuild = buildPort(step)

    const startedAt = await $.clock.now()
    // From the whole command: a native build in a step before the install makes it a build, not an install only.
    const kind = buildKind(e.command)
    const folder = appFolder?.cwd ?? (await $.session.cwd())
    const project = await projectOf($, folder)
    const place = placeOfCommand(e.command, found)
    // Whether the target was built before: one command, three seconds at most, unknown if it can't tell. Skipped for
    // an install only, a configuration it can't read, or a build whose place it doesn't know. Run beside the store
    // reads, so it holds the build back as little as it can.
    const config = configOf(e.command, found.platform)
    const coldCheck = async (): Promise<boolean | null> => {
      if (kind === 'install' || config === null || place === 'unknown') return null
      try {
        const sdk = found.onSimulator ? 'iphonesimulator' : 'iphoneos'
        const ran = await $.process.run(['sh', '-c', coldCheckScript(), 'sh', folder, found.platform, config, sdk], { timeoutMs: 3_000 })
        return coldOf(ran.stdout)
      } catch {
        return null
      }
    }
    const otherPlace = place === 'device' ? 'simulator' : place === 'simulator' ? 'device' : null
    const [cold, here, other, v2, lastAnywhere] = await Promise.all([
      coldCheck(),
      $.store.get(historyKeyV3(project, found.platform, kind, place)),
      otherPlace === null ? Promise.resolve(undefined) : $.store.get(historyKeyV3(project, found.platform, kind, otherPlace)),
      $.store.get(historyKey(project, found.platform, kind)),
      $.store.get(lastBuildKey(found.platform)),
    ])
    const { estimateMs, estimateIsGuess, coldMs, tailMs, tasksTotal } = estimateFor({
      here,
      otherPlace: other,
      v2,
      lastAnywhere,
      platform: found.platform,
      kind,
      cold,
    })
    stopWatching(found.platform)
    await setBuild($, found.platform, () => ({
      ...found,
      port: portOfBuild,
      phase: 'Starting',
      status: 'running' as const,
      startedAt,
      now: startedAt,
      endedAt: null,
      estimateMs,
      estimateIsGuess,
      kind,
      error: null,
      explained: null,
      logPath: null,
      place,
      cold,
      coldMs,
      tailMs,
      tasksTotal,
      tasksSeen: 0,
      builtAt: null,
      fromStart: true,
    }))
    startPolling($)

    // Only when the person turned it on: an iOS build writes the Mac's .local name into the app, not an address the
    // network may block. The rewrite happens before Claude Code's permission check, which sees the rewritten command.
    const shim = found.platform === 'iOS' && (await isStandInOn($)) ? await ensureShim($) : null
    const ran = await next(shim === null ? e : { ...e, command: withShim(e.command, shim) })
    if (ran.deny !== undefined) {
      await setBuild($, found.platform, () => null)
      return ran
    }

    const result = ran.result as { stdout?: string; stderr?: string; backgroundOutputPath?: string } | undefined
    const outputPath = result?.backgroundOutputPath
    if (outputPath === undefined) {
      // Refused before it ran (a permission check, a hook): no output at all, so no build happened.
      if (ran.isError === true && !result?.stdout && !result?.stderr) {
        await setBuild($, found.platform, () => null)
        return ran
      }
      // It ran in the foreground and is over. Interrupted (Esc, a stop) is stopped, whatever it printed.
      const reading = readOutput(`${result?.stdout ?? ''}\n${result?.stderr ?? ''}`)
      const interrupted = (result as { interrupted?: boolean } | undefined)?.interrupted === true
      await finishBuild(
        $,
        found.platform,
        interrupted
          ? { ...reading, hasFailed: true, wasStopped: true, errorKind: 'stopped', explained: STOPPED_TEXT }
          : { ...reading, hasFailed: reading.hasFailed || ran.isError === true },
      )
      return ran
    }
    // Where its output goes is kept with it, so a reload of the plugin can read on from there.
    await setBuild($, found.platform, b => (b === null ? b : { ...b, logPath: outputPath }))
    watchBuild($, found.platform, outputPath)
    return ran
  })

  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    // Niche shows all of this in the notch.
    if (await read($, nicheUp)) return next(e)
    // The band has room for one build: the newest. Niche shows them all.
    const b = (await allBuilds($))[0] ?? null
    const ds = await read($, devices)
    if (e.props.hasSurvey || (b === null && ds === null)) return next(e)

    const { Box, Button, Text, Progress } = $.ui.resolve(e)
    const cs = await read($, connects)
    const now = await $.clock.now()

    // Key 1 presses the first button drawn that takes it, the one that fixes the most; the rest are clicked. A bare
    // digit in an empty prompt presses a band's button, so no second one waits on 2. Ask Claude to start it never
    // takes it: it has Claude run commands, so it takes a real click, not a prompt that happens to start with 1.
    let hotkeyUsed = false
    const hotkey = () => {
      if (hotkeyUsed) return undefined
      hotkeyUsed = true
      return '1'
    }
    const seconds = (from: number) => `${Math.max(0, Math.round((now - from) / 1000))}s`

    // Every row reads the same way: a coloured mark, what it is, its state, the buttons at the end,
    // and, under it, why and what to do in plain words, with the tool's own words dimmed below that.
    const row = (o: {
      key: string
      mark: string
      tone: 'success' | 'warning' | 'error' | 'claude'
      title: string
      status?: string
      note?: string
      actions?: JSX.Element[]
      why?: string | null
      detail?: string | null
      below?: JSX.Element | null
    }) => (
      <Box key={o.key} flexDirection="column">
        <Box flexDirection="row" gap={1}>
          <Text color={o.tone}>{o.mark}</Text>
          <Text bold>{o.title}</Text>
          {o.status ? <Text color={o.tone}>{o.status}</Text> : null}
          {o.note ? <Text dimColor>{o.note}</Text> : null}
          {o.actions && o.actions.length > 0 ? <Box flexGrow={1} /> : null}
          {o.actions ?? null}
        </Box>
        {o.why ? (
          <Box paddingLeft={2}>
            <Text wrap="wrap">{o.why}</Text>
          </Box>
        ) : null}
        {o.detail ? (
          <Box paddingLeft={2}>
            <Text dimColor wrap="truncate-end">{o.detail}</Text>
          </Box>
        ) : null}
        {o.below ? <Box paddingLeft={2}>{o.below}</Box> : null}
      </Box>
    )

    const rows: JSX.Element[] = []

    // ── The app server and the phones ──
    if (ds === null) {
      // Outside an app's folder the rounds stop a while after a build: the build's row then stands alone.
      if (isPolling) rows.push(row({ key: 'checking', mark: '◌', tone: 'claude', title: 'Looking for your phone…' }))
    } else {
      const servers = ds.servers ?? []
      const my = servers.find(s => s.isMine) ?? null
      const branch = shortBranch(my?.branch ?? ds.myBranch ?? null)
      const reachable = ds.list.filter(d => d.link !== 'off')
      const asked = await read($, askedStart)
      if (my === null && asked !== null && now - asked < ASKED_START_MS) {
        // Asked less than a minute ago: say so, with no button, so a second press can't ask twice.
        rows.push(row({ key: 'server', mark: '◌', tone: 'claude', title: 'Asked Claude to start an app server', status: `for ${branch}`, note: seconds(asked) }))
      } else if (my === null) {
        // The plugin starts nothing itself: Claude does, in this window, from words of the plugin's own.
        const askStart = (
          <Button
            key="ask-start"
            label="Ask Claude to start it"
            onPress={async () => {
              await update($, askedStart, () => now)
              await $.prompt.submit({ text: askStartText() })
            }}
          />
        )
        rows.push(
          row({
            key: 'server',
            mark: '✕',
            tone: 'warning',
            title: 'No app server',
            status: `for ${branch}`,
            actions: [askStart],
            why: "Until one runs, your phone can't get this branch's changes.",
          }),
        )
      }

      if (reachable.length === 0) {
        rows.push(
          row({
            key: 'no-phone',
            mark: '✕',
            tone: 'warning',
            title: 'No phone found',
            why: "Unlock your phone and join the Mac's Wi‑Fi, or plug it in with a cable.",
          }),
        )
      }

      for (const d of reachable) {
        const c = cs[deviceKey(d)]
        const state = connectState(d, my?.port ?? null, c, now)
        const key = deviceKey(d)
        const via = d.link === 'cable' ? 'by cable' : 'over Wi‑Fi'
        const connect = (label: string) =>
          my === null ? [] : [<Button key={`connect-${key}`} label={label} hotkey={hotkey()} onPress={() => later($, () => connectDevice($, d, my.port))} />]
        if (state === 'live') {
          rows.push(row({ key, mark: '●', tone: 'success', title: d.name, status: `live from ${branch}`, note: via }))
        } else if (state === 'connecting') {
          rows.push(
            row({ key, mark: '◌', tone: 'claude', title: d.name, status: `restarting the app on ${branch}…`, note: c ? seconds(c.at) : undefined }),
          )
        } else if (state === 'other') {
          rows.push(
            row({
              key,
              mark: '●',
              tone: 'warning',
              title: d.name,
              status: `showing ${shortBranch(ds.servers.find(s => s.port === d.port)?.branch ?? null)}, not ${branch}`,
              actions: connect(`Show ${branch}`),
              why: "It's connected to another window's app server.",
            }),
          )
        } else if (state === 'failed') {
          rows.push(
            row({
              key,
              mark: '✕',
              tone: 'error',
              title: d.name,
              status: c?.isRelease ? 'has a release copy of the app' : "couldn't connect",
              actions: c?.isRelease && my !== null
                ? [
                    <Button
                      key={`debug-${key}`}
                      label="Put the debug build back"
                      hotkey={hotkey()}
                      onPress={async () => {
                        await update($, connects, all => {
                          const { [key]: _, ...rest } = all
                          return rest
                        })
                        await $.prompt.submit({
                          text: debugBackText(d, my.port),
                        })
                      }}
                    />,
                  ]
                : connect('Try again'),
              why: c?.error ?? "The app didn't reach the app server in time. Open it on the phone, then try again.",
              detail: c?.detail ?? null,
            }),
          )
        } else {
          rows.push(
            row({
              key,
              mark: '○',
              tone: 'warning',
              title: d.name,
              status: my === null ? 'no live changes' : `not getting ${branch}'s changes`,
              actions: connect('Connect'),
              why:
                my === null
                  ? null
                  : d.kind === 'Android'
                    ? 'Connect restarts the app on this branch.'
                    : 'Opened from the home screen? Connect restarts the app on this branch.',
            }),
          )
        }
      }
    }

    // ── The build ──
    if (b !== null) {
      // A running build's time is read from the clock, not its last update: it never stands still.
      const elapsed = (b.endedAt ?? (b.status === 'running' ? now : b.now)) - b.startedAt
      const target = ds === null ? null : targetOf(b, ds.list)
      const onto = placeOf(b) ?? target?.name ?? b.platform
      const cantReach = ds !== null && b.target !== '' && b.onSimulator !== true && (target === null || target.link === 'off')
      // Dismiss is never the one key 1 presses: that is kept for what fixes something.
      const dismiss = <Button key="dismiss" label="Dismiss" dimColor onPress={() => setBuild($, b.platform, () => null)} />

      if (b.status === 'running' && b.isLost === true) {
        rows.push(
          row({
            key: 'build',
            mark: '◌',
            tone: 'claude',
            title: `Building for ${onto}`,
            note: clock(elapsed),
            actions: [dismiss],
            why: "The plugin was updated mid-build and can't see this build's progress. The build carries on, and Claude will tell you when it ends.",
            below: <Progress label={`Building for ${onto}`} />,
          }),
        )
      } else if (b.status === 'running') {
        // Where the build says it is, or from its time if further: never back, never past 95% before it ends.
        const { estimateMs, isGuess } = currentEstimate(b)
        const byTime = isGuess ? guessFraction(elapsed, estimateMs) : elapsed / estimateMs
        const fraction = Math.min(0.95, Math.max(b.progress ?? 0, byTime))
        const isLong = elapsed > estimateMs
        rows.push(
          row({
            key: 'build',
            mark: '◌',
            tone: 'claude',
            title: `Building for ${onto}`,
            status: b.phase,
            // A guess is worded as one, and a build past it is not called slow: it may just be the first.
            note: isLong
              ? isGuess
                ? clock(elapsed)
                : `${clock(elapsed)} · taking longer than usual`
              : `${clock(elapsed)} of ${isGuess ? 'about ' : ''}${clock(estimateMs)}`,
            // A build stopped without a last line would otherwise read as running for good.
            actions: isLong ? [dismiss] : undefined,
            why: cantReach ? `${b.target} isn't connected to the Mac, so the build can't reach it. Unlock it and join the Mac's Wi‑Fi.` : null,
            below: <Progress label={`Building for ${onto}`} value={fraction} valueText={`${Math.round(fraction * 100)}%`} color="claude" />,
          }),
        )
      } else if (b.status === 'failed' && b.errorKind === 'stopped') {
        // Stopped by the person (or a kill): nothing to fix, so no Ask Claude to fix it.
        rows.push(
          row({
            key: 'build',
            mark: '■',
            tone: 'claude',
            title: `${b.platform} build stopped`,
            note: `after ${clock(elapsed)}`,
            actions: [dismiss],
          }),
        )
      } else if (b.status === 'failed') {
        const ask = (
          <Button
            key="ask-fix"
            label="Ask Claude to fix it"
            hotkey={hotkey()}
            onPress={async () => {
              await setBuild($, b.platform, () => null)
              await $.prompt.submit({
                text: askFixText(b),
              })
            }}
          />
        )
        rows.push(
          row({
            key: 'build',
            mark: '✕',
            tone: 'error',
            title: `${b.platform} build failed`,
            note: `after ${clock(elapsed)}`,
            actions: [ask, dismiss],
            why: cantReach
              ? `${b.target} isn't connected to the Mac, so the build can't reach it. Unlock it and join the Mac's Wi‑Fi, then build again.`
              : (b.explained ?? explainBuildError(b.error ?? '')),
            detail: b.error,
          }),
        )
      } else {
        // Done: shown until it is dismissed, or for two minutes once the app is live.
        const myPort = ds?.servers.find(s => s.isMine)?.port ?? null
        const isLive = target !== null && target.port !== null && target.port === myPort
        const isSettling = ds !== null && b.endedAt !== null && ds.checkedAt - b.endedAt < RECONNECT_GRACE_MS
        const isOld = b.endedAt !== null && now - b.endedAt > 2 * 60_000
        if (!(isLive && isOld)) {
          rows.push(
            row({
              key: 'build',
              mark: '✓',
              tone: 'success',
              title: b.outcome === 'built' ? `${b.platform} app built` : isLive ? `Live on ${onto}` : `Installed on ${onto}`,
              note: `in ${clock(elapsed)}`,
              actions: [dismiss],
              why:
                target === null || isLive
                  ? null
                  : isSettling
                    ? 'Waiting for the app to connect…'
                    : "The app isn't getting live changes yet: see your phone's line above.",
            }),
          )
        }
      }
    }

    return <Box flexDirection="column">{rows}</Box>
  })
}
