export type BuildStatus = 'running' | 'done' | 'failed'

/** What a finished build left: an app file only, the app on the phone, or the app open on it. */
export type Outcome = 'built' | 'installed' | 'opened'

export type Build = {
  platform: 'iOS' | 'Android'
  target: string
  phase: string
  status: BuildStatus
  startedAt: number
  now: number
  endedAt: number | null
  estimateMs: number
  /** The estimate is a guess: this folder has not built this sort of build before. Missing reads as false. */
  estimateIsGuess?: boolean
  /** The sort of build (`buildKind`), whose past times its estimate comes from. */
  kind?: string
  /** A finished build: what the person has now. */
  outcome?: Outcome | null
  /** The build's own error line, for whoever fixes it. */
  error: string | null
  /** What went wrong and what to do, in plain words. */
  explained: string | null
  /** The error as a short code, for Niche, which words it itself. */
  errorKind?: string | null
  /** Where the build's whole output is, when it ran in the background. */
  logPath: string | null
  /** The app-server port the build named, if any. */
  port?: number | null
  /** A reload of the plugin lost the build's output: its progress can't be read. */
  isLost?: boolean
  /** The build named a Simulator or an Android emulator (`--simulator`, a Simulator's `--udid`, `emulator-5554`). */
  onSimulator?: boolean
  /** When a background build's output last grew; absent until it has printed anything. */
  outputAt?: number
  /** How long its output was then, in bytes: the next read tells growth from standing still by it. */
  outputBytes?: number
  /** Whether the target's build products were missing before it (`coldCheckScript`); null: unknown. */
  cold?: boolean | null
  /** This project's own past builds here that started cold: their usual time, for one outrunning a warm estimate. */
  coldMs?: number | null
  /** This project's own usual time here from "Built" to the end. */
  tailMs?: number | null
  /** This project's usual count of Gradle task lines for a build like it, when its past builds agree. */
  tasksTotal?: number | null
  /** Gradle task lines seen so far, while the whole output has been read. */
  tasksSeen?: number | null
  /** When it reached "Built" or a later phase. */
  builtAt?: number | null
  /** How far along it is, 0 to 0.95, never back (`progressOf`). */
  progress?: number
  /**
   * The estimate revised while it runs, on what is settled (built, or past a warm estimate onto the project's own
   * cold time): never a guess. `estimateMs` stays the one it started with, so a ring drawn from it never goes back.
   */
  revisedEstimateMs?: number
  /** It has printed a line only a compiling build prints: a "Built" or later phase counts only after one. */
  sawCompiling?: boolean
  /** Where it builds, for its history (`placeKey`); absent on builds from before it was kept. */
  place?: 'device' | 'simulator' | 'unknown'
  /** Watched from its start: what was seen of it (built time, task lines) is whole, and is kept with its time. */
  fromStart?: boolean
}

/** One real phone or tablet the Mac knows. */
export type Device = {
  name: string
  kind: 'iPhone' | 'iPad' | 'Android'
  /** The iPhone or iPad's UDID, for devicectl; an Android device's adb serial. */
  udid: string | null
  /** How the Mac reaches it: by cable, over Wi-Fi, or not at all. */
  link: 'cable' | 'wifi' | 'off'
  /** The app on it is connected to the app server (Metro), so it gets live changes. */
  isLive: boolean
  /** The port of the app server it is live on, when it is. */
  port: number | null
}

export type Devices = {
  list: Device[]
  /** The app servers that answer: their port, the branch of the folder each runs in, and
   * whether that folder is this session's. */
  servers: Array<{ port: number; branch: string | null; isMine: boolean }>
  /** The Mac's Bonjour name (example-mac.local), which Connect points the app at. */
  macName: string | null
  /** The branch this window's folder is on. */
  myBranch: string | null
  /** When this was read, for a build's reconnect grace. */
  checkedAt: number
}

/** The last Connect for one device: the app restarted, pointed at an app server. */
export type Connect = {
  status: 'connecting' | 'failed'
  port: number
  at: number
  /** What went wrong and what to do, in plain words. */
  error: string | null
  /** The tool's own error line, for whoever fixes it. */
  detail: string | null
  /** The app on the phone is a release copy, which never asks an app server. */
  isRelease?: boolean
}

declare module 'claude-code' {
  interface PluginState {
    'build-watch': {
      /** The single build of the version before; moved into `builds` when the plugin starts. */
      build: Build | null
      /** One build per platform, so an iOS and an Android build run side by side. */
      builds: Partial<Record<Build['platform'], Build>>
      devices: Devices | null
      connects: Record<string, Connect>
      /** Niche, the notch app, is running and shows phones and builds: the band steps aside. */
      nicheUp: boolean
      /** When this window's Ask Claude to start it was pressed, until a server serves it. */
      askedStart: number | null
    }
  }
}
