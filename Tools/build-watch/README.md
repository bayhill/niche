# build-watch

A Claude Code plugin for React Native work, and the other half of Niche's Test devices. Inside each Claude Code
session it sees what Niche cannot: a build the session runs, its output and how it ends. It tells Niche through files
under `~/Library/Application Support/Niche/build-watch/`, in the format `Sources/PhonesModule/Contract.swift`
describes (version 1). Each side ignores the other's files of another version: Niche skips such a session file and
logs it, and the plugin ignores such a request. When the two change that format, they change together, in one pull
request.

Without Niche, it draws the same rows above Claude Code's prompt: the build's progress, the phones and the dev
servers. While Niche runs, it leaves all of that to the notch, and reads no phones or dev servers itself.

## Loading it

It is a mod: `hooks/register.tsx`, run by Claude Code's plugin engine.

**With Niche, kept up to date.** Niche.app carries the plugin that matches it, in a marketplace of its own
(`Contents/Resources/BuildWatchPlugin`). Set it up from Test devices' settings: Set Up Build Tracking copies it to
`~/Library/Application Support/Niche/build-watch-plugin`, backs up `~/.claude/settings.json`, and runs
`claude plugin marketplace add` and `claude plugin install build-watch@niche-build-watch` (What this changes shows the
exact commands and settings first).

From then on, each time Niche starts with Test devices on (after an update too), it replaces that folder with the copy
it carries, when they differ. Claude Code reads a folder marketplace in place, so every session started after that
runs the new plugin; one already open keeps the old until it restarts. Each build of Niche gives its plugin a version
of its own, and should Claude Code still run an older one, Niche asks it to update too. A copy installed from any other
folder is left alone.

A folder named in `CLAUDE_CODE_PLUGIN_DIRS` (below) takes the place of the installed plugin, which would then never
run: Test devices' settings say so, and the entry is yours to remove. The plugin's learned build times and app ids start
over once on the switch, as Claude Code keeps them per install; later updates keep them.

**From this folder, while working on it**, for one session:

    claude --plugin-dir /path/to/niche/Tools/build-watch

or for every session, by naming the folder in `CLAUDE_CODE_PLUGIN_DIRS` under `env` in `~/.claude/settings.json`.

## What it does

- **Follows a build.** A Bash command that builds and installs an app (`react-native run-ios` or `run-android`,
  `npm run ios:…` or `android:…`, Gradle's assemble and install tasks) is followed to its end: its phase, its time
  against the last one, and on failure the error in plain words, with Ask Claude to Fix It. Its output is read every
  second, every five once it has printed nothing for five minutes (it may have been killed without an exit line), and
  no more once it has ended or its row is dismissed. A build sent off on its own (`./gradlew assembleDebug > log &`)
  is not followed: the command ends in seconds while the build goes on, so its end says nothing of the build's. A
  group sent off whole (`( … ) &`) counts too; a build a later `wait` waits for, or one beside another sent off, is
  followed.
- **Watches the phones and dev servers**, only while Niche isn't running: the dev servers on ports 8081–8099
  (`lsof`), which window's folder and branch each serves (`ps`, `git`), and the iPhones, iPads and Android devices
  (`xcrun devicectl`, `ioreg`, `adb`), with which server each one's app is live on. Every second while something is
  under way (a build that still prints, the 45 seconds after it, a Connect); every five seconds while idle in a
  folder that holds a React Native app, while a finished build's row still shows, or while a running build has
  printed nothing for five minutes (it may have been stopped without saying so); elsewhere not at all. `devicectl` and the
  branches are read at most every ten seconds. Niche counts as running while its heartbeat, `niche.json`, is under
  15 seconds old and its process is alive (checked every two seconds); when it quits, the plugin takes over again.
- **Connects a phone.** Restarts the app on a phone pointed at this window's dev server (`devicectl … process launch`,
  or `adb` `reverse`, `force-stop` and a launch).
- **Asks Claude to start a dev server, for an older Niche.** Niche no longer offers Ask Claude to start it, but the
  plugin still answers an older Niche that does: a prompt of the plugin's own words, for this window's Claude to
  start one in the background on the first free port, and to ask before `npm install`. The plugin itself starts
  nothing.
- **Estimates a build.** At a build's start, beside reading its history, one command (three seconds at most) looks
  whether its target was built before: for iOS, in Xcode's DerivedData (`~/Library/Developer/Xcode/DerivedData`),
  the folder whose `info.plist` names this project's workspace and that has built products, and whether it holds an
  app for the configuration and for a phone or the Simulator; for Android, whether `android/app/build/outputs/apk`
  holds an `.apk` named for the variant (`app-staging-debug.apk` for `stagingDebug`). It says it can't tell, and the
  build is kept as neither, unless it is sure: no such folder (a build folder set elsewhere), an Android folder that
  holds only other `.apk`s (another variant's, or a flavour's under another name), a configuration it can't read from
  the build's own step (`--mode "$MODE"`), or a package script (`npm run ios:dev`), whose builds are also kept apart
  from both places, since it may build for either. The estimate is then the median of this project's own recent
  builds of the same platform, sort, place (a phone or tablet, or a Simulator or emulator) and start (built before or
  not), sure once there are two; one of its own start goes before many of the other, as a guess. A build whose start
  it can't tell goes by all of them, as a guess where some were told apart. With none here, the nearest history, as a
  guess (the older history without places is sure once it has two, never for a build known to be cold). A guess's ring
  follows `1 - e^(-elapsed / estimate)`, about 63% at its estimate. While a build runs, the ring moves on by what it
  shows when that is further than its time: once built (seen compiling first, so an "Installing the app" before
  Gradle starts is no build done), the project's own time from there to the end; for Gradle, its task lines of the
  project's usual count. It never goes back, and waits at 95% until the build ends. The estimate it started with
  stays in Niche's status file; one revised on what is settled (built, or past a warm estimate onto the project's own
  cold time) goes beside it, so a ring drawn from the first never jumps back.
- **Answers Niche.** Reads the request files Niche leaves (Ask Claude to Fix It and Dismiss; from an older Niche,
  also Put the Debug Build Back and Ask Claude to Start It) and acts on those that are recent, of a known kind and carry no free text; all but
  Dismiss become a prompt in the session, in the plugin's own words. Ask Claude to Start It is held to the button's
  limits where it arrives: once a minute at most, and not while a server serves the window, read afresh then.

## What it changes on the Mac

- Only with the `ipconfig` stand-in turned on (below): `~/.claude/build-watch/bin/ipconfig`.
- Under `~/Library/Application Support/Niche/build-watch/`: a status file per session. Niche removes what is left
  over: a session's file a day after it was last written.
- Its own state in Claude Code's plugin store: the last eight builds of each start (built before, not, unknown) per project (a worktree counts
  towards the repository it belongs to), platform, sort of build and place, each with its time, when it was built, whether its
  target was built before and its Gradle task lines (older histories, of times alone, are still read), the last whole build's time per platform (an install of an app already built, `--binary-path`, takes seconds and is not counted), which app ids belong to which
  phone, and per project folder the app a build launched and the port an Android build asked for.

Nothing is installed on a phone, and a dev server is never stopped.

## The `ipconfig` stand-in (off by default)

**Why.** A React Native Debug build for iOS writes the Mac's address into the app, from `ipconfig getifaddr en0`:
the Wi‑Fi address. Some networks (an office's, a guest network) keep phones from reaching it, and an app opened from
the home screen then waits 30 seconds for the dev server and iOS closes it. The Mac's `.local` name reaches it on any
network.

**What it does.** With the option on, the plugin writes `~/.claude/build-watch/bin/ipconfig`, a short script that
answers `getifaddr` with the Mac's `.local` name (`/usr/sbin/scutil --get LocalHostName`) and passes everything else
to `/usr/sbin/ipconfig`. It then changes each iOS build command Claude runs (one it follows, above) from
`<command>` to `export PATH='<home>/.claude/build-watch/bin':"$PATH"; <command>`. Nothing else's `PATH` changes, and
no shell file is touched. Android builds are left as they are.

**What to know before turning it on.**

- It changes what goes into the app: the `.local` name in place of the Wi‑Fi address, for every `ipconfig getifaddr`
  that command runs, whichever interface it asks about. If you are debugging the app's own networking, leave it off.
- The command is changed before Claude Code's permission check, not after: a plugin can rewrite a tool call only
  where it receives it (`tool.call`), which comes before the check, and the input is fixed once the call is allowed.
  So the prompt asks you about `export PATH=…; <command>`, not the command Claude proposed, and an allow rule written
  for the bare command, such as `Bash(npx react-native run-ios:*)`, may no longer match it: expect to be asked.

**Turning it on.** In `/config`, under build-watch, turn on "Build iOS apps with the Mac's .local name"; or in
`~/.claude/settings.json`:

    "pluginConfigs": { "build-watch": { "options": { "ipconfigStandIn": true } } }

The plugin reads the setting at each iOS build, so turning it off again stops the rewrite from the next build on,
with no restart. A setting reset, or a row missing from `/config`, counts as off. The script stays in
`~/.claude/build-watch/bin/` until you remove it, and nothing runs it without the rewrite.

## Tests

    claude plugin test Tools/build-watch

They need Claude Code 2.1.335 or later: the test of Niche's requests answers `fs.remove`, which the test kit of
2.1.331 does not know, and fails there. The rest pass on 2.1.331 too.

The `ipconfig` stand-in, a shell script these tests cannot run, is run by the real shell in Niche's suite
(`swift test --filter StandInScriptTests`), from this folder's source.

The samples in the tests are shaped like real tool output; the names, ids and addresses in them are made up.
