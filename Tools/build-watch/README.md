# build-watch

A Claude Code plugin for React Native work, and the other half of Niche's Test devices. Inside each Claude Code
session it sees what Niche cannot: a build the session runs, its output and how it ends. It tells Niche through files
under `~/Library/Application Support/Niche/build-watch/`, in the format `Sources/PhonesModule/Contract.swift`
describes (version 1). When the two change that format, they change together, in one pull request.

Without Niche, it draws the same rows above Claude Code's prompt: the build's progress, the phones and the dev
servers. While Niche runs, it leaves all of that to the notch.

## Loading it

It is a mod: `hooks/register.tsx`, run by Claude Code's plugin engine. Load it from this folder, for one session:

    claude --plugin-dir /path/to/niche/Tools/build-watch

or for every session, by naming the folder in `CLAUDE_CODE_PLUGIN_DIRS` under `env` in `~/.claude/settings.json`.

## What it does

- **Follows a build.** A Bash command that builds and installs an app (`react-native run-ios` or `run-android`,
  `npm run ios:…` or `android:…`, Gradle's assemble and install tasks) is followed to its end: its phase, its time
  against the last one, and on failure the error in plain words, with Ask Claude to Fix It.
- **Watches the phones and dev servers.** In a folder that holds a React Native app, every second: the dev servers on
  ports 8081–8099 (`lsof`), which window's folder and branch each serves (`ps`, `git`), and the iPhones, iPads and
  Android devices (`xcrun devicectl`, `ioreg`, `adb`), with which server each one's app is live on.
- **Connects a phone.** Restarts the app on a phone pointed at this window's dev server (`devicectl … process launch`,
  or `adb` `reverse`, `force-stop` and a launch).
- **Starts a dev server** for the window, on the next free port (`npx --no-install react-native start`), and leaves
  it running. Only where the folder's packages are installed (`node_modules/.bin/react-native` there or in a folder
  above): elsewhere it says to run `npm install` first, so npx never downloads React Native from npm and runs it.
- **Answers Niche.** Reads the request files Niche leaves (Ask Claude to Fix It, Put the Debug Build Back, Dismiss)
  and acts on those that are recent, of a known kind and carry no free text; the first two become a prompt in the
  session.

## What it changes on the Mac

- `~/.claude/build-watch/bin/ipconfig`: a stand-in for `ipconfig`. The plugin rewrites an iOS build command the
  session runs to put that folder first on its `PATH`. A Debug build writes the Mac's address into the app with
  `ipconfig getifaddr`; the stand-in answers the Mac's `.local` name, which a phone reaches on any network, and
  passes everything else to `/usr/sbin/ipconfig`.
- Under `~/Library/Application Support/Niche/build-watch/`: a status file per session, and for a dev server it
  started, an owner note and its output in `servers/`.
- Its own state in Claude Code's plugin store: the last build's time per platform, which app ids belong to which
  phone, and per project folder the app a build launched and the port an Android build asked for.

Nothing is installed on a phone, and a dev server is never stopped.

## Tests

    claude plugin test Tools/build-watch

The samples in the tests are shaped like real tool output; the names, ids and addresses in them are made up.
