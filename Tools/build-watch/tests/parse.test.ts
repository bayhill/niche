import { describe, expect, test } from 'claude-code/testing'

import { buildKind, buildStep, coldOf, configOf, currentEstimate, estimateFor, mainCheckout, buildPort, detectBuild, estimateOf, explainBuildError, guessFraction, historyKey, historyKeyV3, lastBuildKey, placeKey, placeOf, placeOfCommand, progressOf, readOutput, recordsOf, settledEstimate, targetOf, taskLines, withBuildTime, withRecord } from '../hooks/register'
import type { Device } from '../types'

describe('detectBuild', () => {
  test('reads the device from the build step only, never from quoted text or another command', () => {
    // A heredoc that mentions a Simulator before a build to a phone: the phone.
    const heredoc = detectBuild(`cat <<'EOF' > notes.md\nUse --simulator "iPhone 17" for screenshots\nEOF\nnpx react-native run-ios --device "Work iPhone"`)
    expect(heredoc).toEqual({ platform: 'iOS', target: 'Work iPhone', onSimulator: false })
    // A grep for run-ios before a Gradle install: an Android phone build, not the Simulator.
    const grep = detectBuild(`grep 'react-native run-ios' docs && cd android && ./gradlew installDebug`)
    expect(grep).toEqual({ platform: 'Android', target: '', onSimulator: false })
    // A device name in double quotes is still the device.
    expect(detectBuild('npx react-native run-ios --udid "00008110-000A1B2C3D4E5F6"')?.target).toBe('00008110-000A1B2C3D4E5F6')
  })

  test('a device picked from a prompt is not the Simulator', () => {
    expect(detectBuild('npx react-native run-ios --list-devices')).toEqual({ platform: 'iOS', target: '', onSimulator: false })
    expect(detectBuild('npx react-native run-ios --interactive')?.onSimulator).toBe(false)
    // Plain run-ios still builds for the Simulator.
    expect(detectBuild('npx react-native run-ios')?.onSimulator).toBe(true)
  })

  test('finds an iOS build and its device', async () => {
    expect(
      detectBuild('npx react-native run-ios --scheme Notes --device "Work iPhone" --no-packager 2>&1 | tail -30'),
    ).toEqual({ platform: 'iOS', target: 'Work iPhone', onSimulator: false })
  })
  test('finds a Gradle build', async () => {
    expect(detectBuild('(cd android && ./gradlew :app:assembleDebug)')?.platform).toBe('Android')
  })
  test('leaves other commands alone', async () => {
    expect(detectBuild('pgrep -fl xcodebuild')).toBe(null)
    expect(detectBuild('tail -5 build.output')).toBe(null)
  })
  test('a build named only inside written or searched-for text is no build', async () => {
    const heredoc = "cat >> t.test.ts <<'EOF'\nawait $.tool.call({ command: 'npx react-native run-ios' })\nEOF\nclaude plugin test ."
    expect(detectBuild(heredoc)).toBe(null)
    expect(detectBuild("grep -n 'react-native run-android' notes.md")).toBe(null)
  })
  test('a real build after a heredoc is still found', async () => {
    const both = "cat > a.txt <<EOF\nhello\nEOF\nnpx react-native run-ios --device 'Test iPhone'"
    expect(detectBuild(both)).toEqual({ platform: 'iOS', target: 'Test iPhone', onSimulator: false })
  })
  test('a Simulator or an emulator is named as such, never taken for a phone', async () => {
    const sim = 'RCT_METRO_PORT=8085 npx react-native run-ios --udid C7B0E422-8CA6-487D-BDBE-8547AE06A4C3 --scheme NCSPlus --port 8085'
    expect(detectBuild(sim)).toEqual({ platform: 'iOS', target: 'C7B0E422-8CA6-487D-BDBE-8547AE06A4C3', onSimulator: true })
    expect(detectBuild('npx react-native run-ios --simulator "iPhone 17"')).toEqual({ platform: 'iOS', target: 'iPhone 17', onSimulator: true })
    expect(detectBuild('npx react-native run-android --device emulator-5590')?.onSimulator).toBe(true)
    // A real iPhone's UDID, and a device by name or serial, are phones.
    expect(detectBuild('npx react-native run-ios --udid 00008120-000C6C6A1162601E')).toEqual({ platform: 'iOS', target: '00008120-000C6C6A1162601E', onSimulator: false })
    expect(detectBuild('npx react-native run-android --device R5GL33TMT2P')?.onSimulator).toBe(false)
    expect(placeOf({ platform: 'iOS', target: 'C7B0E422-8CA6-487D-BDBE-8547AE06A4C3', onSimulator: true })).toBe('the Simulator')
    expect(placeOf({ platform: 'iOS', target: 'Work iPhone', onSimulator: false })).toBe('Work iPhone')
    // Not guessed as the only phone in reach.
    const phone = { name: 'Test iPhone', udid: 'U1', kind: 'iPhone', link: 'cable' } as unknown as Device
    expect(targetOf({ platform: 'iOS', target: 'C7B0E422-8CA6-487D-BDBE-8547AE06A4C3', onSimulator: true }, [phone])).toBe(null)
    expect(targetOf({ platform: 'iOS', target: '' }, [phone])).toBe(phone)
  })
  test('a Simulator is known by its UDID under --device too, and an emulator under --deviceId', async () => {
    expect(detectBuild('npx react-native run-ios --device C7B0E422-8CA6-487D-BDBE-8547AE06A4C3')?.onSimulator).toBe(true)
    expect(detectBuild('npx react-native run-android --deviceId emulator-5554')).toEqual({ platform: 'Android', target: 'emulator-5554', onSimulator: true })
    expect(detectBuild('npx react-native run-android --deviceId R5GL33TMT2P')).toEqual({ platform: 'Android', target: 'R5GL33TMT2P', onSimulator: false })
  })
  test('run-ios with no device builds for the Simulator; a bare --device is the phone plugged in', async () => {
    expect(detectBuild('npx react-native run-ios --scheme Notes')).toEqual({ platform: 'iOS', target: '', onSimulator: true })
    expect(detectBuild('npx react-native run-ios --device --mode Release')).toEqual({ platform: 'iOS', target: '', onSimulator: false })
    expect(detectBuild('npx react-native run-ios --device')?.onSimulator).toBe(false)
    // A script's own flags are not seen: it may name a phone, so it is not taken for the Simulator.
    expect(detectBuild('npm run ios:dev')?.onSimulator).toBe(false)
  })
})

test('a build sent off on its own is not followed: the command ends long before it does', () => {
  const S = '/w/e2e'
  // As an agent ran it: Gradle under nohup in the background, the command over five seconds later.
  expect(
    detectBuild(
      `(cd android && nohup ./gradlew :app:assembleNcsPlusDebug -PreactNativeDevServerPort=8085 > ${S}/gradle.log 2>&1 &)\nnohup npx react-native start --port 8085 > ${S}/metro.log 2>&1 &\nsleep 5; echo started`,
    ),
  ).toBeNull()
  expect(detectBuild('npx react-native run-android > /tmp/build.log 2>&1 &')).toBeNull()
  // A redirect's & sends nothing off; a build in the foreground is followed even beside one sent off.
  expect(detectBuild('cd android && ./gradlew assembleDebug 2>&1 | tail -5')?.platform).toBe('Android')
  expect(detectBuild('npx react-native run-android &> /tmp/build.log')?.platform).toBe('Android')
  expect(detectBuild('npx react-native start --port 8081 & npx react-native run-android')?.platform).toBe('Android')
  expect(detectBuild("echo 'a & b' && npx react-native run-ios")?.platform).toBe('iOS')
})

// The review's cases, each run against the command as an agent might write it.
test('a build sent off is told apart from one in the foreground, however the command is written', () => {
  // Sent off: a continued line, a subshell or a brace group sent off whole.
  expect(detectBuild('./gradlew \\\n:app:assembleDebug > log 2>&1 &')).toBeNull()
  expect(detectBuild('(cd android && ./gradlew assembleDebug > log 2>&1; echo done) &')).toBeNull()
  expect(detectBuild('{ ./gradlew assembleDebug > log; } &')).toBeNull()
  // The foreground build is the one followed, and named.
  expect(detectBuild('npx react-native run-ios > ios.log 2>&1 & npx react-native run-android')?.platform).toBe('Android')
  // `wait` waits for the builds sent off before it.
  expect(detectBuild('npx react-native run-android & npx react-native run-ios & wait')).not.toBeNull()
  expect(detectBuild('./gradlew assembleDebug > log & wait $!')?.platform).toBe('Android')
  // An & in double quotes or a comment, or an input redirect's, sends nothing off.
  expect(detectBuild('npx react-native run-ios --device "Tom & Jerry iPhone"')).toEqual({ platform: 'iOS', target: 'Tom & Jerry iPhone', onSimulator: false })
  expect(detectBuild('./gradlew installDebug # build & install')?.platform).toBe('Android')
  expect(detectBuild('./gradlew assembleDebug <&-')?.platform).toBe('Android')
})

test('an expansion or a brace list is part of its step, not a group', () => {
  expect(detectBuild('./gradlew -PreactNativeDevServerPort=${PORT} :app:installDebug')?.platform).toBe('Android')
  expect(detectBuild('./gradlew -p $(pwd)/android assembleDebug')?.platform).toBe('Android')
  expect(detectBuild('npx react-native run-ios --port ${PORT} --device "Work iPhone"')).toEqual({ platform: 'iOS', target: 'Work iPhone', onSimulator: false })
  expect(detectBuild('cp app.{apk,bak} && ./gradlew installDebug')?.platform).toBe('Android')
  // Sent off from inside an expansion's step still counts.
  expect(detectBuild('./gradlew -p $(pwd) assembleDebug > log &')).toBeNull()
})

test("a build's port comes from its own step", () => {
  const command = 'npx react-native start --port 8085 > metro.log & npx react-native run-android'
  expect(buildPort(buildStep(command) ?? command)).toBeNull()
  expect(buildStep('npx react-native start --port 8081 & ./gradlew installRelease')).toBe(' ./gradlew installRelease')
})

describe('readOutput', () => {
  test('a finished iOS install', async () => {
    const r = readOutput(
      'info Building\nsuccess Installed the app on the device.\ninfo Launching "notesApp"\nsuccess Successfully launched the app\n\n[exited with code 0]\n',
    )
    expect(r.hasFailed).toBe(false)
    expect(r.exitCode).toBe(0)
    expect(r.phase).toBe('Opening the app')
  })
  test('still compiling', async () => {
    const r = readOutput('info Building (using "xcodebuild -workspace ...")\n')
    expect(r.exitCode).toBe(null)
    expect(r.phase).toBe('Compiling')
  })
  test('a failure behind a tail, which exits 0', async () => {
    const r = readOutput(
      '/Users/x/ios/Foo/Bar.swift:12:5: error: cannot find type Baz in scope\n** BUILD FAILED **\nerror Failed to build ios project.\n[exited with code 0]\n',
    )
    expect(r.hasFailed).toBe(true)
    expect(r.error).toBe('Bar.swift:12:5: error: cannot find type Baz in scope')
  })
  test('android: the benign Error type 3 is not a failure, and the app still needs opening', async () => {
    // The end of a real build on 2026-12-03: installed, then the CLI opened a screen the app hasn't got.
    const r = readOutput(`info Installing the app on the device "R5XX0000000"...
Performing Streamed Install
Success
info Starting the app on "R5XX0000000"...
Starting: Intent { act=android.intent.action.MAIN cat=[android.intent.category.LAUNCHER] cmp=com.example.notesapp/com.example.notesapp }
Error type 3
Error: Activity class {com.example.notesapp/com.example.notesapp} does not exist.
error Failed to start the app.
Error: Command failed with exit code 1: /opt/homebrew/share/android-commandlinetools/platform-tools/adb -s R5XX0000000 shell am start
info Run CLI with --verbose flag for more details.

[exited with code 1]
`)
    expect(r.hasFailed).toBe(false)
    expect(r.needsOpening).toBe(true)
    expect(r.launchedAndroid).toBe('com.example.notesapp')
  })
  test('android: an install that failed is a failure all the same', async () => {
    const r = readOutput('info Installing the app...\nFailure [INSTALL_FAILED_INSUFFICIENT_STORAGE]\nerror Failed to install the app.\n[exited with code 1]\n')
    expect(r.hasFailed).toBe(true)
    expect(r.needsOpening).toBe(false)
  })
})

describe('buildPort', () => {
  test('reads the app server port a build names', async () => {
    expect(buildPort('npx react-native run-ios --device "Work iPhone" --no-packager --port 8082')).toBe(8082)
    expect(buildPort('npx react-native run-ios')).toBe(null)
    expect(buildPort('(cd android && ./gradlew :app:assembleDebug -PreactNativeDevServerPort=8082)')).toBe(8082)
  })
})

// Read from this Mac's failed builds on 2026-12-02 and 03: the CLI hides Xcode's own words.
const NO_DEVICE = `exit 1
error Failed to build ios project. "xcodebuild" exited with error code '70'. To debug build logs further, consider building your app with Xcode.app, by opening 'NotesApp.xcworkspace'.

[exited with code 0]
`
const IN_XCODE = `- Building the app.........
info 💡 Tip: Make sure that you have set up your development environment correctly, by running npx react-native doctor.
error export CLANG_WARN_DOCUMENTATION_COMMENTS\\=YES
error export GCC_WARN_PEDANTIC\\=YES
error Failed to build ios project. "xcodebuild" exited with error code '65'. To debug build logs further, consider building your app with Xcode.app, by opening 'NotesApp.xcworkspace'.
`

// The React Native CLI's end when the phone was locked: built and installed, then iOS would not open the app.
const LOCKED_AT_OPENING = `success Successfully built the app
info Installing and launching your app on Test iPhone
success Installed the app on the device.
info Launching "notesApp"
error Failed to launch the app on simulator, ERROR: The application failed to launch. (com.apple.dt.CoreDeviceError error 10002 (0x2712))
           The request to open "notesApp" failed. (FBSOpenApplicationServiceErrorDomain error 1 (0x01))
           BSErrorCodeDescription = RequestDenied
           NSLocalizedFailureReason = The request was denied by service delegate (SBMainWorkspace) for reason: Locked ("Unable to launch notesApp because the device was not, or could not be, unlocked").
               BSErrorCodeDescription = Locked

[exited with code 0]`

test('ios: a locked phone that would not open the app is no failed build', () => {
  const r = readOutput(LOCKED_AT_OPENING)
  expect(r.hasFailed).toBe(false)
  expect(r.lockedAtOpening).toBe(true)
  // Locked before it installed: a failure, as before.
  const notInstalled = LOCKED_AT_OPENING.replace('success Installed the app on the device.\n', '')
  expect(readOutput(notInstalled).hasFailed).toBe(true)
  expect(readOutput(notInstalled).explained).toContain('locked')
})

describe('a failed build, in plain words', () => {
  test('the real ones', async () => {
    expect(readOutput(NO_DEVICE).explained).toContain("couldn't find the phone")
    expect(readOutput(IN_XCODE).explained).toContain('failed inside Xcode')
    // Its own line is the failure, not the settings it dumped.
    expect(readOutput(IN_XCODE).error).toContain('Failed to build ios project')
  })
  test('signing lines in a build that failed on code are no signing error', async () => {
    const log = 'CodeSign /Users/m/Library/Developer/…/Notes.app\nProvisioning Profile: "iOS Team Provisioning Profile"\n' +
      'AppDelegate.swift:12:3: error: cannot find x in scope\n** BUILD FAILED **\n'
    expect(explainBuildError(log)).toContain("native code doesn't compile")
  })
})

test('a build is an assemble-only or a run, in debug or release', () => {
  expect(buildKind('npx react-native run-ios --device "Åsa’s iPhone"')).toBe('run')
  expect(buildKind('cd android && ./gradlew assembleDebug')).toBe('assemble')
  expect(buildKind('cd android && ./gradlew assembleRelease')).toBe('assemble-release')
  expect(buildKind('cd android && ./gradlew installDebug')).toBe('run')
  expect(buildKind('npx react-native run-ios --mode Release')).toBe('run-release')
  expect(buildKind('npm run android:dev')).toBe('run')
  // Only putting an app already built on the phone: seconds, its own sort.
  expect(buildKind('npm run android:ncsPlus -- --device R5XX --port 8082 --binary-path android/app/build/app.apk')).toBe('install')
  expect(buildKind('npx react-native run-ios --binary-path build/App.app')).toBe('install')
  // Built first, then installed: a whole build.
  expect(buildKind('(cd android && ./gradlew :app:assembleNcsPlusDebug) && npm run android:ncsPlus -- --binary-path android/app/build/app.apk')).toBe('run')
  expect(buildKind('npx react-native build-android --mode release && npx react-native run-android --binary-path app.apk')).toBe('run-release')
  expect(buildKind('npm run build:android && npm run android:x -- --binary-path app.apk')).toBe('run')
  // What comes after the install builds nothing, and quoted text is no step.
  expect(buildKind('npm run android:x -- --binary-path app.apk 2>&1 | tee /tmp/gradlew.log; adb reverse --list')).toBe('install')
  expect(buildKind("git commit -m 'skip --binary-path' && npx react-native run-android")).toBe('run')
  expect(buildKind('git commit -m "Install with --binary-path" && npx react-native run-android')).toBe('run')
  expect(buildKind(`echo "it's" && npx react-native run-ios --binary-path build/App.app && echo 'ok'`)).toBe('install')
  // The install is the step that runs the app with --binary-path; a step that only mentions it installs nothing.
  expect(
    buildKind('grep -r -- --binary-path node_modules/@react-native-community/cli-platform-android && ./gradlew assembleDebug && npx react-native run-android --binary-path app.apk'),
  ).toBe('run')
  expect(buildKind('grep -r -- --binary-path node_modules/x && npx react-native run-android --binary-path app.apk')).toBe('install')
  // Native builds the step before it runs, under other names.
  for (const before of [
    'npm run android:build',
    'yarn android:build',
    'pnpm run build:android',
    'bun run ios:archive',
    'cd android && gradle assembleDebug',
    'bundle exec fastlane android build',
    'npx react-native run-android',
    'npx expo run:android',
    'xcodebuild -workspace ios/App.xcworkspace -scheme App',
  ]) {
    expect(buildKind(`${before} && npm run android:x -- --binary-path app.apk`)).toStartWith('run')
  }
  // Steps that build no app: the install after them is still an install.
  for (const before of [
    'yarn build',
    'npm run build',
    'cd android && ./gradlew --stop',
    'cd android && ./gradlew clean',
    'cat /tmp/gradlew.log',
    'xcodebuild -version',
  ]) {
    expect(buildKind(`${before} && npx react-native run-ios --binary-path build/App.app`)).toBe('install')
  }
})

test('an estimate is the median of past builds, else a guess that says so', () => {
  expect(estimateOf([60_000, 300_000, 70_000], 999, 'iOS')).toEqual({ estimateMs: 70_000, estimateIsGuess: false })
  expect(estimateOf([60_000, 80_000], 999, 'iOS')).toEqual({ estimateMs: 70_000, estimateIsGuess: false })
  // No history in this folder: the last build anywhere, then the fixed guess; both are guesses.
  expect(estimateOf(undefined, 90_000, 'iOS')).toEqual({ estimateMs: 90_000, estimateIsGuess: true })
  expect(estimateOf(['x', -1], undefined, 'Android')).toEqual({ estimateMs: 180_000, estimateIsGuess: true })
  // An install guesses seconds, never the last whole build; one with a history of its own uses it.
  expect(estimateOf(undefined, 600_000, 'Android', 'install')).toEqual({ estimateMs: 30_000, estimateIsGuess: true })
  expect(estimateOf([4_000], 600_000, 'Android', 'install')).toEqual({ estimateMs: 4_000, estimateIsGuess: false })
})

test('the history keeps the newest eight build times', () => {
  const nine = withBuildTime([1, 2, 3, 4, 5, 6, 7, 8], 9)
  expect(nine).toEqual([2, 3, 4, 5, 6, 7, 8, 9])
  expect(withBuildTime(undefined, 5)).toEqual([5])
  // Version 2: times kept before installs were told apart from builds are not read.
  expect(historyKey('/w/app', 'iOS', 'run')).toBe('durations:v2:/w/app:iOS:run')
  expect(lastBuildKey('Android')).toBe('last-v2-Android')
})

test('a build ended by a signal was stopped, not failed by an error', () => {
  const stopped = readOutput('info Building\n[exited with code 130]')
  expect(stopped.hasFailed).toBe(true)
  expect(stopped.wasStopped).toBe(true)
  expect(stopped.errorKind).toBe('stopped')
  const failed = readOutput('** BUILD FAILED **\n[exited with code 143]')
  expect(failed.wasStopped).toBe(false)
  expect(readOutput('error: x\n[exited with code 1]').wasStopped).toBe(false)
})

test("a worktree's builds count towards the project it belongs to", () => {
  expect(mainCheckout('gitdir: /w/app/.git/worktrees/PH-1\n', '/w/app-worktrees/PH-1')).toBe('/w/app')
  expect(mainCheckout('gitdir: ../app/.git/worktrees/wt', '/w/rel')).toBe('/w/app')
  expect(mainCheckout('gitdir: /w/sub/.git/modules/x', '/w/sub/x')).toBeNull()
})

// ─── Estimates, v3 ─────────────────────────────────────────────────────────

const base = { otherPlace: undefined, v2: undefined, lastAnywhere: undefined, platform: 'iOS' as const, kind: 'run', cold: null }

test('a build\'s history is kept by place: a Simulator\'s never mixes with a phone\'s', () => {
  expect(placeKey({ onSimulator: true })).toBe('simulator')
  expect(placeKey({ onSimulator: false })).toBe('device')
  expect(placeKey({})).toBe('device')
  expect(placeKey({ onSimulator: false, place: 'unknown' })).toBe('unknown')
  expect(historyKeyV3('/w/app', 'iOS', 'run', 'simulator')).toBe('durations:v3:/w/app:iOS:run:simulator')
})

test("a package script's build goes to a place of its own: it may build for either", () => {
  expect(placeOfCommand('npm run ios:dev', { onSimulator: false, target: '' })).toBe('unknown')
  expect(placeOfCommand('npm run android:release', { onSimulator: false, target: '' })).toBe('unknown')
  expect(placeOfCommand('npm run ios:dev -- --device "X"', { onSimulator: false, target: 'X' })).toBe('device')
  expect(placeOfCommand('npx react-native run-ios', { onSimulator: true, target: '' })).toBe('simulator')
  expect(placeOfCommand('npx react-native run-ios --device "X"', { onSimulator: false, target: 'X' })).toBe('device')
  // A script mentioned in a comment or a quote is no package script.
  expect(placeOfCommand('npx react-native run-android # not npm run android:x', { onSimulator: false, target: '' })).toBe('device')
})

test('records keep only what reads right, newest eight', () => {
  expect(recordsOf([{ ms: 5 }, { ms: -1 }, 'x', null, { ms: 9, builtMs: 20, cold: 'yes', tasks: 0 }, { ms: 9, builtMs: 4, cold: true, tasks: 3 }]))
    .toEqual([{ ms: 5 }, { ms: 9 }, { ms: 9, builtMs: 4, cold: true, tasks: 3 }])
  expect(recordsOf([60_000, 70_000])).toEqual([])
  expect(recordsOf(undefined)).toEqual([])
  const nine = Array.from({ length: 9 }, (_, i) => ({ ms: i + 1 })).reduce<unknown>((h, r) => withRecord(h, r), [])
  expect((nine as Array<{ ms: number }>).map(r => r.ms)).toEqual([2, 3, 4, 5, 6, 7, 8, 9])
})

test('the newest eight are kept of each class: warm builds never push out the rare cold ones', () => {
  const withCold = [{ ms: 500, cold: true }, ...Array.from({ length: 9 }, (_, i) => ({ ms: i + 1, cold: false }))]
    .reduce<unknown>((h, r) => withRecord(h, r), [])
  const kept = withCold as Array<{ ms: number; cold?: boolean }>
  expect(kept.map(r => r.ms)).toEqual([500, 2, 3, 4, 5, 6, 7, 8, 9])
  expect(estimateFor({ ...base, here: kept, cold: true })).toMatchObject({ estimateMs: 500, coldMs: 500 })
})

test('the estimate is the median of the newest five here, a guess until there are two', () => {
  expect(estimateFor({ ...base, here: [{ ms: 100 }] })).toMatchObject({ estimateMs: 100, estimateIsGuess: true })
  expect(estimateFor({ ...base, here: [{ ms: 100 }, { ms: 300 }] })).toMatchObject({ estimateMs: 200, estimateIsGuess: false })
  const seven = [900, 900, 100, 200, 300, 400, 500].map(ms => ({ ms }))
  expect(estimateFor({ ...base, here: seven }).estimateMs).toBe(300)
})

test('a build of a known class goes by its own class once it has two of them, else by all here', () => {
  const here = [{ ms: 150, cold: false }, { ms: 170, cold: false }, { ms: 480, cold: true }, { ms: 500, cold: true }, { ms: 160, cold: null }]
  expect(estimateFor({ ...base, here, cold: true })).toMatchObject({ estimateMs: 490, estimateIsGuess: false, coldMs: 490 })
  expect(estimateFor({ ...base, here, cold: false })).toMatchObject({ estimateMs: 160, estimateIsGuess: false })
  expect(estimateFor({ ...base, here, cold: null }).estimateMs).toBe(170)
  // One of its own class goes before many of the other, as a guess: a cold build is never sure on warm times.
  const oneCold = [{ ms: 150, cold: false }, { ms: 170, cold: false }, { ms: 480, cold: true }]
  expect(estimateFor({ ...base, here: oneCold, cold: true })).toMatchObject({ estimateMs: 480, estimateIsGuess: true, coldMs: 480 })
  // None of its class here: all here, as a guess.
  expect(estimateFor({ ...base, here: oneCold.slice(0, 2), cold: true })).toMatchObject({ estimateMs: 160, estimateIsGuess: true, coldMs: null })
})

test("a start that can't be told is a guess where the history tells cold from warm, as a first build in a new worktree", () => {
  const warm = [200_000, 205_000, 210_000, 212_000, 215_000].map(ms => ({ ms, cold: false }))
  expect(estimateFor({ ...base, here: warm, cold: null })).toMatchObject({ estimateMs: 210_000, estimateIsGuess: true })
  // Nothing here told apart (package scripts, installs): sure, as before.
  expect(estimateFor({ ...base, here: [{ ms: 100 }, { ms: 300 }], cold: null })).toMatchObject({ estimateIsGuess: false })
})

test('with nothing here, the nearest history that has some, a guess but for two of the older times', () => {
  expect(estimateFor({ ...base, here: [], otherPlace: [{ ms: 100, cold: true }, { ms: 300, cold: false }], cold: true }))
    .toMatchObject({ estimateMs: 100, estimateIsGuess: true })
  expect(estimateFor({ ...base, here: [], otherPlace: [{ ms: 100 }, { ms: 300 }] })).toMatchObject({ estimateMs: 200, estimateIsGuess: true })
  // The older history without places, once it has two: as sure as it was before places were kept.
  expect(estimateFor({ ...base, here: [], v2: [100, 300] })).toMatchObject({ estimateMs: 200, estimateIsGuess: false })
  expect(estimateFor({ ...base, here: [], v2: [100] })).toMatchObject({ estimateMs: 100, estimateIsGuess: true })
  // Those times mix cold and warm: a cold build is a guess on them.
  expect(estimateFor({ ...base, here: [], v2: [200_000, 213_000], cold: true })).toMatchObject({ estimateMs: 206_500, estimateIsGuess: true })
  expect(estimateFor({ ...base, here: [], lastAnywhere: 90_000 })).toMatchObject({ estimateMs: 90_000, estimateIsGuess: true })
  expect(estimateFor({ ...base, here: 'junk' })).toMatchObject({ estimateMs: 4 * 60_000, estimateIsGuess: true })
  expect(estimateFor({ ...base, here: [], kind: 'install' })).toMatchObject({ estimateMs: 30_000, estimateIsGuess: true })
})

test('what a build is revised by comes from here: the tail after Built, and Gradle task counts only when they agree', () => {
  const here = [{ ms: 200, builtMs: 150, tasks: 1000 }, { ms: 220, builtMs: 160, tasks: 1050 }]
  expect(estimateFor({ ...base, here })).toMatchObject({ tailMs: 55, tasksTotal: 1025 })
  expect(estimateFor({ ...base, here: [{ ms: 200, tasks: 1000 }, { ms: 220, tasks: 1500 }] }).tasksTotal).toBeNull()
  expect(estimateFor({ ...base, here: [{ ms: 200, tasks: 1000 }] }).tasksTotal).toBeNull()
  expect(estimateFor({ ...base, here: [{ ms: 200 }] })).toMatchObject({ tailMs: null, coldMs: null })
})

const at = { estimateMs: 200_000, isGuess: false, phase: 'Compiling', builtElapsedMs: null, tailMs: null, tasksSeen: null, tasksTotal: null, prev: 0 }

test('progress follows the estimate, waits at 95%, and never goes back', () => {
  expect(progressOf({ ...at, elapsedMs: 100_000 })).toBe(0.5)
  expect(progressOf({ ...at, elapsedMs: 100_000, prev: 0.7 })).toBe(0.7)
  expect(progressOf({ ...at, elapsedMs: 199_000 })).toBe(0.95)
  expect(progressOf({ ...at, elapsedMs: 900_000 })).toBe(0.95)
  // A guess is drawn as a curve along its own estimate: 1 - e^-(elapsed / estimate), about 63% at the estimate.
  expect(progressOf({ ...at, isGuess: true, elapsedMs: 120_000 })).toBe(guessFraction(120_000, 200_000))
  expect(Math.abs(guessFraction(200_000, 200_000) - 0.632) < 0.001).toBe(true)
  expect(Math.abs(guessFraction(28_000, 30_000) - 0.607) < 0.001).toBe(true)
  // With no estimate at all, along three minutes: about half at two.
  expect(Math.abs(guessFraction(120_000) - 0.487) < 0.005).toBe(true)
  expect(guessFraction(120_000, 0)).toBe(guessFraction(120_000))
})

test("a running build's estimate is its revised one once settled, never a guess, else the one it started with", () => {
  expect(currentEstimate({ estimateMs: 100, estimateIsGuess: true })).toEqual({ estimateMs: 100, isGuess: true })
  expect(currentEstimate({ estimateMs: 100, estimateIsGuess: true, revisedEstimateMs: 300 })).toEqual({ estimateMs: 300, isGuess: false })
  expect(currentEstimate({ estimateMs: 100 })).toEqual({ estimateMs: 100, isGuess: false })
})

test('a build ahead of its usual pace shows it: once built by its own tail, while Gradle compiles by its task lines', () => {
  // Built at a minute, with half a minute of tail usual here: two thirds, though the time says less.
  expect(progressOf({ ...at, elapsedMs: 60_000, phase: 'Built', builtElapsedMs: 60_000, tailMs: 30_000 })).toBe(60_000 / 90_000)
  expect(progressOf({ ...at, elapsedMs: 60_000, tasksSeen: 900, tasksTotal: 1000, tailMs: 20_000 })).toBe(60_000 / (60_000 / 0.9 + 20_000))
  // Behind its pace (half its tasks, later than the estimate's half), the time decides.
  expect(progressOf({ ...at, elapsedMs: 150_000, tasksSeen: 500, tasksTotal: 1000, tailMs: 20_000 })).toBe(0.75)
  // Too few lines yet to go by, or no tail to add: the time alone.
  expect(progressOf({ ...at, elapsedMs: 5_000, tasksSeen: 10, tasksTotal: 1000, tailMs: 20_000 })).toBe(5_000 / 200_000)
  expect(progressOf({ ...at, elapsedMs: 60_000, tasksSeen: 900, tasksTotal: 1000 })).toBe(60_000 / 200_000)
})

test('the estimate moves only on what is settled: built, or the project\'s own cold time past a warm one', () => {
  const st = { estimateMs: 200_000, phase: 'Compiling', builtElapsedMs: null, tailMs: null, coldMs: null }
  expect(settledEstimate({ ...st, elapsedMs: 100_000 })).toBeNull()
  expect(settledEstimate({ ...st, elapsedMs: 250_000, coldMs: 500_000 })).toBe(500_000)
  expect(settledEstimate({ ...st, elapsedMs: 250_000 })).toBeNull()
  expect(settledEstimate({ ...st, elapsedMs: 250_000, coldMs: 240_000 })).toBeNull()
  expect(settledEstimate({ ...st, elapsedMs: 250_000, phase: 'Installing on the device', coldMs: 500_000 })).toBeNull()
  expect(settledEstimate({ ...st, elapsedMs: 130_000, phase: 'Built', builtElapsedMs: 120_000, tailMs: 30_000 })).toBe(150_000)
  expect(settledEstimate({ ...st, estimateMs: 150_000, elapsedMs: 130_000, phase: 'Built', builtElapsedMs: 120_000, tailMs: 30_000 })).toBeNull()
})

test('Gradle task lines are counted at the start of a line only', () => {
  expect(taskLines('> Task :app:preBuild UP-TO-DATE\n> Task :app:compileDebugKotlin\nsaid > Task :x\n')).toBe(2)
  expect(taskLines('- Building the app\n')).toBe(0)
})

test('the start check reads cold, warm, or nothing it can tell', () => {
  expect(coldOf('cold\n')).toBe(true)
  expect(coldOf('warm')).toBe(false)
  expect(coldOf('unknown')).toBeNull()
  expect(coldOf('')).toBeNull()
  expect(coldOf(null)).toBeNull()
})

test('the configuration a build names, as its build folders name it', () => {
  expect(configOf('npx react-native run-ios --device "X"', 'iOS')).toBe('Debug')
  expect(configOf('npx react-native run-ios --mode Staging', 'iOS')).toBe('Staging')
  expect(configOf('npx react-native run-android --mode=release', 'Android')).toBe('release')
  expect(configOf('./gradlew installDebug', 'Android')).toBe('debug')
  expect(configOf('npx react-native run-android', 'Android')).toBe('debug')
})

test("the configuration is read from the build's own step, and not at all when it can't be", () => {
  // Another step's flag, a comment, a file name: not the build's.
  expect(configOf('npx webpack --mode production && npx react-native run-ios', 'iOS')).toBe('Debug')
  expect(configOf("grep -- '--mode Release' docs.md; npx react-native run-ios", 'iOS')).toBe('Debug')
  expect(configOf('npx react-native run-ios # --mode Release', 'iOS')).toBe('Debug')
  expect(configOf('cat /tmp/installDebug.log; ./gradlew assembleRelease', 'Android')).toBe('release')
  // Flavours, as their .apk is named.
  expect(configOf('npx react-native run-android --mode stagingDebug', 'Android')).toBe('staging-debug')
  expect(configOf('./gradlew :app:installStagingDebug', 'Android')).toBe('staging-debug')
  // A quoted value as a whole; a variable or a package script: can't tell.
  expect(configOf('npx react-native run-ios --mode "Release Staging"', 'iOS')).toBe('Release Staging')
  expect(configOf('npx react-native run-ios --mode "$MODE"', 'iOS')).toBeNull()
  expect(configOf('npx react-native run-ios --mode=$MODE', 'iOS')).toBeNull()
  expect(configOf('npm run android:release', 'Android')).toBeNull()
})
