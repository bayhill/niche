import { describe, expect, test } from 'claude-code/testing'

import { buildPort, detectBuild, explainBuildError, readOutput } from '../hooks/register'

describe('detectBuild', () => {
  test('finds an iOS build and its device', async () => {
    expect(
      detectBuild('npx react-native run-ios --scheme Notes --device "Work iPhone" --no-packager 2>&1 | tail -30'),
    ).toEqual({ platform: 'iOS', target: 'Work iPhone' })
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
    expect(detectBuild(both)).toEqual({ platform: 'iOS', target: 'Test iPhone' })
  })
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
