<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/logo/niche-wordmark-white.svg">
    <img src="docs/logo/niche-wordmark.svg" alt="Niche" width="300">
  </picture>
</h1>

A home for the MacBook notch: a native macOS app that lives in it. Drop images on the notch and they are converted to WebP next to
the originals, using the last-used settings. Around that it keeps a few glanceable tools in one sheet of dark Liquid
Glass.

- **Convert** — PNG, JPEG, HEIC and more to WebP (libwebp), with quality, lossless, max-edge and metadata options.
  Originals are never modified and existing files are never overwritten. Convert Again, in a finished file's menu,
  converts the original file once more with the current options.
- **Shelf** — hold file references in the notch and drag them out later. A click shows an item in Quick Look
  (a second click, Space or Esc closes it). On hover, a card offers Reveal in Finder and Remove; in a widget one cell
  wide or tall, where items are rows, a row offers Reveal in Finder alone. Each item's menu also copies or removes it.
- **Clipboard** — recent text, links, images and colours. Filter by kind from the header's menu, and pin a clip to
  keep it first while Niche runs. Off until turned on in Settings; kept in memory only.
- **Now Playing** — title, artist, artwork and transport, also beside the closed notch.
- **Calendar** — the next meeting, from the calendars macOS knows about, with a Join button for Teams, Meet, Zoom and Webex links.
  Five minutes before a meeting the notch grows and says so, until it is answered (the lead time is a setting, as is off).
  For a call the reminder comes two minutes before. Join opens the Teams or Zoom app directly when it is installed, and pauses what is playing.
  Copy Link, in a meeting's menu, copies its call link.
- **Claude Code sessions** — which sessions are running and which one is waiting; the header counts those waiting
  for you. With alerts on, a session whose turn ended while work that will wake it still runs (agents, builds,
  tests or CI) says what it is waiting on ("Waiting on 2 agents") and stays with the working ones until that work is
  done; a dev server or a log left running in the background does not hold it. Read from Claude Code's own
  session files; alerts beside the notch are a separate opt-in.
- **Screenshots** — the last day's screenshots as they are taken: drag one out, convert it to WebP or put it on the
  Shelf. Copy Text copies the words in a screenshot, read on this Mac. Off until turned on in Settings; read from
  the folder macOS saves them in, never moved or deleted.
- **Colour** — pick any pixel on screen and copy it as hex, rgb, oklch or Display P3, with a contrast check between two picks.
  A swatch's menu copies it in any of them, whichever one a click copies.
- **Dev servers** — the local servers listening on this Mac: open one in the browser, copy its address or stop it.
  Show QR Code, in a server's menu, opens it on a phone on the same network. Off until turned on in Settings.
- **Builds** — the latest GitHub Actions run for chosen repositories, on the branch that is checked out, through the
  GitHub CLI that is already signed in. A running build counts its elapsed time. Off until turned on in Settings.
- **Pull requests** — your open pull requests on GitHub and those waiting for your review, each with one status
  ("Checks failed", "Ready to merge"), through the GitHub CLI that is already signed in, or, without it, Sign In
  with GitHub or a read-only token you paste in Settings. They are grouped as
  GitHub's own Inbox groups them: Needs your review, Needs your teams' review, Needs action, Ready to merge, Waiting for
  review or checks and Your drafts, then Recently merged for yours merged in the last 24 hours; the Home widget leaves Recently merged to
  the tab. A blue dot marks a row with something new on it until you open it: a comment or review, checks passing or
  failing, Ready to merge, a new review request, new commits on one you review, or one of yours merged by someone
  else. One of yours closed by someone else leaves the list, so it has no row to mark: it is only said beside the
  notch. When one changes in a way that matters it says so there, never with a banner or a sound. Off until turned
  on in Settings.
- **Test devices** — for React Native apps: the iPhones, iPads and Android devices on this Mac against the dev
  servers (Metro, ports 8081–8099) running here: which project's code each one runs live, and a button to run
  another's on it. "How it works" on its tab says what a device and a project need to be listed. With the
  build-watch plugin for Claude Code (in `Tools/build-watch`, shipped inside Niche.app and set up from Test devices'
  settings), also each session's build progress and which dev server it builds for, and Ask Claude to fix it. Only
  the devices the Mac can reach now are listed. Niche never starts a dev server itself. A tab of its own, or a widget
  on Home. Off until turned on in Settings.

The panel opens on the tab that was used last; a setting in General makes it always open on Home.

## Requirements

- macOS 26 on a Mac with a notch. On a display without one, a virtual notch appears when there is something to
  show (an activity, a drag, the hotkey) and is invisible otherwise. Niche lives on one display at a time.
- The Xcode 26 or later command-line toolchain (Swift 6.2+). There is no Xcode project; everything builds with SwiftPM.
- For Builds, the GitHub CLI (`gh`), signed in. Pull requests uses it too when it is installed, and then needs gh
  2.21.0 or later, the first whose `gh api` sends a list (`-f 'ids[]=…'`), which it uses to look up pull requests
  that left a list; without gh it uses Sign In with GitHub or a pasted token instead.

## Build and install

    scripts/bundle.sh        # builds, signs and installs ~/Applications/Niche.app
    scripts/run.sh           # (re)starts the installed app

`scripts/bundle.sh` quits a running Niche and replaces the copy in `~/Applications`; `INSTALL=0 scripts/bundle.sh`
only builds `build/Niche.app`.

There are no releases: an update is a pull request merged into `main` since your copy was built. Niche checks for
them (see Privacy) and lists them in Settings › General. **Update** there fetches `main` into the clone your copy was
built from and builds it in a copy of the code kept for updating alone, in `~/Library/Caches/Niche/source`, so your
clone's branch, checkout and uncommitted work are never touched. If the build succeeds, the new app is put in place
of the old one and Niche reopens; when anything fails, the installed copy stays as it was and Settings shows the log.
The first update makes that copy and builds everything, so it takes a while. The new copy is signed with the very
certificate the installed one was, found by its SHA-1 and not by its name, and the update stops when that certificate
is not in the keychain rather than sign with another one or ad-hoc, which would make macOS ask for every permission
again. A copy that was signed ad-hoc can be updated too, and macOS then asks again; it keeps asking after each update
unless "Niche Local Signing" is in the keychain, which the update then signs with. Settings says so beside the update.

Update is offered whenever it loses nothing, and Niche then also says so beside the notch, at most once a day; that
message's button, Review…, opens Settings › General, and nothing is built or installed until Update is clicked
there. A copy built from `main` gets the newest `main`. A copy built from a branch you have not merged yet keeps it: Update takes the
commit your copy was built from, adds the newest `main` to it with a merge in the updater's copy of the code, and
builds that, so you keep your changes and get everyone else's. When your branch and `main` change the same lines, the
update stops before building and your copy stays as it was; Settings then says to merge `main` into your branch and
build again, and Update is not offered until you have. A copy built with uncommitted changes is told about new
merges in Settings only, and updated by hand: the updater cannot see those changes. Updates assume pull requests are
merged with merge commits: after a squash or rebase merge, `main` no longer has your branch's commits, so Update keeps
adding `main` to the old branch.

`scripts/bundle.sh` signs with the identity named in `NICHE_SIGN_IDENTITY` (default `Niche Local Signing`; a
certificate's SHA-1 works too, and is needed when two certificates share a name) and falls back to ad-hoc signing
when that identity is not in the keychain, or has expired, and says which. Ad-hoc builds work, but macOS treats every
rebuild as a new app and asks again for Calendar, Automation and folder access. To avoid that, create a self-signed
code-signing certificate once: Keychain Access → Certificate Assistant → Create a Certificate, type "Code Signing",
with the name above. Keychain Access makes it valid for a year: when it expires, make a new one, and macOS asks for
those permissions once more. The app is signed with the hardened runtime either way.

## Using it

- **The first time Niche opens**, the notch opens on its own with a welcome card: three tips and Continue. Home
  starts with three widgets side by side, Calendar, Now Playing and Claude; on a Mac without Claude Code (no
  `~/.claude` folder) Convert takes Claude's place. Nothing is turned on that was off.
- **Open the panel** by hovering over the notch, clicking it or pressing ⌃⌥N. It opens on Home; it can open on the
  tab used last instead, and hovering can be left to swell the notch only (Settings › General). It
  closes a moment after the pointer leaves it, whatever was clicked inside, but stays while Home is arranged, a
  button is held (a drag or a resize) or one of its menus is open.
- **Drop images on the notch** to convert them. Hold ⌥ while dropping to put the files on the Shelf instead.
- **Settings** open from the menu bar icon, from the gear in the panel, or by opening the app again. Each feature
  has a page there, with its one on/off switch at the top.
- **Clipboard, Screenshots, Dev servers, Builds, Pull requests and Test devices** are off until turned on at the top of their page
  in Settings. Any feature can be turned off the same way.
- **Home** is a grid of three columns and two rows, arranged in place: the button beside Settings starts arranging.
  Drag a widget to move it (widgets it lands on move into the cells it left), drag its corner to resize it, press "–"
  to remove it from Home (it keeps its tab), and "+" in the band to add any feature that is not on Home: room is
  made for it, in a free cell, a new column or row, or by shrinking the other widgets. The quiet "+" just past the
  grid's left, right or bottom edge adds an empty column there or a row below, up to four columns and three rows;
  the panel grows to that side, so the widgets stay put. Every change is kept at once; Done or Escape ends arranging, a
  column or row left empty is removed, and the panel goes back under the notch. Outside arranging, Home fills its
  width: where columns are empty, the columns in use share the panel's width, so one widget alone is as wide as Home
  and two side by side get half each. Its rows stay as arranged.
  Every feature that is on has a tab in the band, whether or not it is also on Home; Home is an extra. Every
  feature can go on Home as a widget, at its smallest size or larger, and double-clicking a widget selects its tab. Only
  turning a feature off in Settings takes its tab away, and its widget with it.
  Tabs run Calendar, Now Playing, Shelf, Clipboard, Screenshots, Convert, Colour, Claude, Dev servers, Test devices, Builds, Pull requests.
- **Widget sizes** are columns × rows, any span from a widget's smallest up to the grid: one to four columns by one
  to three rows. Every widget can be 1×1 except Test devices, which starts at 2×1 or 1×2. A bigger widget shows
  more of the same, never more kinds of thing: a list shows more whole rows, and at 3×2 or larger, the size of a tab,
  several show their whole page. Three rows need a third row on Home, four columns a fourth column.

- **Test devices** has a tab of its own, and can also go on Home. Run opens a device's app with a project's code; a live one's "Live from …" line is the menu that moves it to another.
  A device's right-click menu on the tab hides it until it next comes into reach (Settings › Test devices shows
  them all again), and ends adb's connection to an Android device over Wi‑Fi. Without the build-watch plugin for
  Claude Code, each server's app is found from the `package.json` in its folder; with it, builds and Ask Claude to
  fix it appear too. A server started in an app's `ios` or `android` folder, where the app's code may not build (an
  import alias such as `~/` is set from the folder it starts in), says so on its row and on the widget.
- **Launch at login** is off until it is turned on in Settings › General.
- **Updates** are described under the version in Settings › General, with Check Now beside them, or Update when
  there is one to install. The menu bar icon's menu has "Check for Updates…", which checks and opens them, and reads
  "Update Niche…" while there is one; the message beside the notch opens them too.

## What macOS asks for, and why

| Permission | Asked when | Used for |
|---|---|---|
| Calendar (full access) | Calendar is connected | Reading the next event and its meeting link |
| Automation of Spotify or Music | Now Playing falls back to AppleScript | Asking the player what is playing |
| Automation of Terminal or iTerm | Its button under Settings › Claude › Opening a session is pressed | Bringing forward the window and tab that run a Claude Code session |
| Desktop, Documents or Downloads folder | Screenshots is turned on, or a file there is converted | Listing recent screenshots; writing the WebP next to the original |
| Pasting from other apps | Clipboard is turned on | Reading what was copied |

None is needed for converting images dropped from a folder Niche can already read.

For development:

    swift build
    swift test
    scripts/run.sh --fixtures --force-state expanded    # sample data, panel pinned open
    scripts/smoke.sh                                    # tests, bundle, a conversion, a capture of every state
    swift run -c release webpify -q 80 image.png        # the converter as a command-line tool (--help lists the flags)
    swift run NotchPlayground --force-state expanded    # the notch layer alone, with stand-in modules

The debug flags are documented in `Sources/NotchCore/DebugOptions.swift`; `--page` takes a module id such as `shelf`,
`colour` or `devServers`. `scripts/smoke.sh` needs an unlocked display and Screen Recording permission for the terminal.

## How it is put together

| Path | What |
|---|---|
| `Sources/NotchCore` | The contract every module implements, and the design kit (tokens, motion, components) |
| `Sources/NotchUI` | The notch window: shape, states, hover, drag and drop, the expanded panel |
| `Sources/ImageEngine`, `Sources/webpify` | Decode, normalise and encode to WebP; the command-line tool |
| `Sources/GitHubSupport` | What the features that read GitHub through `gh` share: finding and running `gh`, GitHub's dates, "Updated …" |
| `Sources/*Module` | One target per module; each depends on `NotchCore` (`ConvertModule` also on `ImageEngine`, `BuildsModule` and `PullRequestsModule` on `GitHubSupport`) |
| `Sources/NicheApp` | The app: wires modules together, Settings, launch at login |
| `Sources/Updates` | Whether `main` has pull requests the installed copy lacks, and starting `scripts/update.sh` |
| `Sources/NotchCoreTesting`, `Sources/NotchPlayground` | Fakes and off-screen rendering for tests; the notch layer as a stand-alone program |
| `Tests` | One test target per source target (Swift Testing) |
| `Resources`, `scripts` | `Info.plist`, entitlements and icon; build, run and smoke-test scripts |
| `Support/ClaudePlugin` | The optional Claude Code plugin that reports session events |
| `Vendor/MediaRemoteAdapter` | Vendored helper for Now Playing |

`CONTRIBUTING.md` has the rules the code follows.

## Privacy

Niche has no telemetry and no accounts. It makes four kinds of network request, all optional: when Now Playing
falls back to AppleScript for Spotify, it downloads the album artwork from the address Spotify reports (over https,
without keeping a copy on disk); when
Builds is turned on, it runs the GitHub CLI (`gh run list`) for the repositories added in Settings; when
Pull requests is turned on, it runs `gh api graphql` against github.com for your open pull requests and those waiting
for your review, and between those asks `gh api notifications` whether anything changed, reading only the answer's
headers (`gh` makes those calls itself, with its own sign-in; without `gh`, Niche sends the same requests to
api.github.com itself, with a token: the one Sign In with GitHub gets, through GitHub's device flow at
`github.com/login/…`, or one pasted in its Settings); and while
"Check for updates" is on (Settings › General, on by default), it asks the remote of the clone it was built from for
`main` (`git ls-remote`) a little after launch, after each wake from sleep and once a day, and fetches `main` only
when that has moved. For a clone of a repository on GitHub it asks github.com over https as nobody, with no SSH key,
no credential helper and no keychain, so a check never makes an SSH agent or a password manager ask for approval.
That includes an SSH remote under a host alias from `~/.ssh/config`, once `ssh -G` (which only reads the config and
connects to nothing) says it stands for github.com. Only a repository GitHub does not show to everyone, or a remote
somewhere else, is asked the way the clone itself asks. Nothing is built until **Update** is clicked, which fetches through the clone's own remote.

What it reads:

- **Clipboard** is off by default, skips anything marked concealed or transient and anything copied from a
  password manager, and is never written to disk.
- **Claude Code sessions** reads the session files under `~/.claude/sessions` to list what is running, and the
  automatic session title from each session's transcript under `~/.claude/projects`. While a session waits on
  background work, the transcript is also read for the notice that a task was killed or stopped. Only the title
  line and the stopped task's id are kept; nothing else in the transcript is. Claude is on by default; turn it off
  at the top of its page in Settings. At first launch Niche also checks whether `~/.claude` exists, and nothing
  more, to decide whether Claude starts on Home.
- **Claude Code alerts** are off by default. Enabling them in Settings installs a small plugin through the `claude`
  CLI, which adds two entries to `~/.claude/settings.json`. The plugin passes a few short fields per event (never
  tool input or tool output, and of background work still running only each task's id, type, status and kind; a session title, which Claude Code may
  derive from the prompt, is one of them), and the app deletes each event after reading it.
- **Builds** never sees a token: it uses the `gh` that is installed and signed in, and does nothing without it.
  Enterprise tokens and `GH_HOST` in the environment are not passed on to `gh`, and a repository whose remote is on a
  host other than github.com is added only after that host is confirmed in Settings.
- **Pull requests** holds a token only without `gh`: the one Sign In with GitHub gets, or one you paste, each kept
  in the Keychain (service `dev.bayhill.niche.pull-requests`), sent only to api.github.com, and used only while `gh`
  is not installed, and never sent on if GitHub redirects. Sign Out and Remove Token in its Settings remove them from
  the Keychain, and so does turning Pull requests off. GitHub still honours them until you revoke them there (Niche
  has no client secret to revoke a sign-in, and cannot delete a token), so Settings then says where, after a relaunch
  too, until you hide it: the sign-in under Settings → Applications → Authorized OAuth Apps, a pasted token under
  Settings → Personal access tokens. A pasted classic token, rather than a fine-grained read-only one, is pointed out
  in Settings. GitHub asks Sign In with GitHub for read and write access to private
  repositories (`repo read:org`), as it has no read-only choice, but Niche only reads. An organisation that restricts
  OAuth apps hides its pull requests from Sign In with GitHub until an owner approves Niche; the page names it. To say what changed
  while Niche was closed, it keeps a small file, `~/Library/Application Support/Niche/PullRequests/memory.json`: for
  each pull request its id, number, repository, the list it is in, its state and status and when it last changed; the
  review requests already seen, by id, with the time of your own last comment or review on each, so one is not
  announced twice; which rows are unread, by id; and a hash of your login (SHA-256, unsalted: it tells one account
  from another, but anyone who guesses your login can check it). No titles, no descriptions. A file older than a week is deleted when read, one of another account
  is replaced by the first answer, and signing out or removing the token that was in use deletes it. Turning Pull
  requests off deletes it too, and removes both tokens from the Keychain (an item an earlier build saved and this one
  may not delete has its secret overwritten instead). A pull request's title shows beside the notch when it changes, unless Show titles beside the
  notch is turned off in its Settings.
- **Dev servers** reads the list of listening processes with `lsof` and only stops a process when its Stop button is
  clicked twice.
- **Test devices** is off by default. While on, it reads the processes listening on ports 8081–8099 and the live
  connections to them (`lsof`), each server's folder, parent processes and branch (the process table, `git`), the
  `package.json` in that folder (or, for a server in an `ios` or `android` folder, the one above it), the phones
  (`xcrun devicectl`, `adb`, `ioreg`), the Mac's network addresses and name (`ifconfig`, `scutil`), and which apps
  each app server has (`http://localhost:<port>/json/list`). It keeps a connection open to each app server's
  `ws://localhost:<port>/events` to hear when it builds the app for iOS or Android; that stream also carries the
  app's logs, which are dropped unread, and Niche never sends anything on it. While another phone or another app is
  on the same app server, it looks up each iPhone and iPad's name on the local network (`dscacheutil`, the name
  `devicectl` gives, such as `Your-iPhone.local`), at most once a minute, and asks an Android phone for its own
  connections (`adb shell ss`) where adb's can't tell them, to tell their connections apart. While an Android phone
  is on an app server, it reads how much that server sent over each of adb's connections (`nettop`), as an app's
  download of its code is how its load shows. It reads the login shell's `PATH` once to find `adb` and `git`. With
  the build-watch plugin, it also reads the status files
  the plugin writes for each Claude Code session.

What it changes on the Mac:

- Settings in macOS preferences (`dev.bayhill.niche`).
- `~/Library/Application Support/Niche`: the Shelf's list of file references, colour picks, and, with Claude Code
  alerts on, the plugin copy, an event folder and up to three backups of `~/.claude/settings.json`.
- `~/Library/Caches/Niche`: things that can be rebuilt: the log and status of the last update, and, once **Update**
  has been clicked, the updater's copy of the code and its build folders (several hundred MB). Deleting it is safe;
  the next update makes it again.
- The clone Niche was built from: only its `origin/main`, fetched when an update check finds `main` has moved and
  when **Update** is clicked. Its `FETCH_HEAD` is left as it was, none of its hooks run and no gc or maintenance is
  started in it. A branch is put together with `main` in the updater's copy, never in the clone. And the
  installed app, which an update replaces.
- With Test devices on: on a button press, or when the plugin reports an iOS install, it restarts the app on a phone
  (`devicectl … process launch`, or `adb` `reverse`, `force-stop` and a launch). From a device's menu, it ends adb's
  Wi‑Fi connection to an Android device (`adb disconnect`). A phone paired over Wireless debugging, which adb finds
  over mDNS and connects to by itself, may be connected again by adb soon after, so Disconnect may not stick for it;
  this is untested, for want of such a phone. Niche starts nothing itself: no
  dev server, no build. It writes a heartbeat and request files under `build-watch/` in the
  Application Support folder for the build-watch plugin (Ask Claude to fix it, Put the debug build back), which the plugin turns into a prompt of its own words in that session. It removes what the two leave
  over there once a day old, and keeps under `phones/` the app ids it has learned per phone, which dev server
  process and branch each phone's app last loaded from, the connections that app held to it (the Mac's network
  interface and the phone's address and port) and, for an iPhone or iPad, its page ids on that server, so a restart
  of Niche still tells a stale app. Set Up Build Tracking
  in its settings installs the build-watch plugin into Claude Code from Niche's copy, after a backup of
  `~/.claude/settings.json`; from then on Niche replaces `build-watch-plugin/` there with the copy it carries at start,
  when the two differ. Nothing is installed on
  a phone, and an app server is never stopped.
- Converted images, next to the originals. A file dragged from an app that only promises it (Mail, Photos, a
  browser) is saved to `~/Downloads` first and converted there.
- With launch at login on: a login item, or `~/Library/LaunchAgents/dev.bayhill.niche.login.plist` when macOS
  refuses a login item for a locally signed app.
- A global hotkey, ⌃⌥N, which can be turned off in Settings › General.

## Uninstalling

1. Turn off Claude Code alerts in Settings if they were on (this removes the plugin from Claude Code), and launch
   at login.
2. Quit Niche and delete `~/Applications/Niche.app`.
3. Delete `~/Library/Application Support/Niche`, `~/Library/Caches/Niche` and, if it exists,
   `~/Library/LaunchAgents/dev.bayhill.niche.login.plist`.
4. `defaults delete dev.bayhill.niche` removes the settings, and `tccutil reset All dev.bayhill.niche` the
   permissions.

## Caveats

- Now Playing reads the system's media state through Apple's private MediaRemote framework, by way of
  [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter). It can stop working with a macOS update, and
  it rules out the Mac App Store. Spotify and Music have an AppleScript fallback.
- The app is not sandboxed and not notarised. It is built to be compiled and run on your own Mac.
- Niche is an independent project. It is not affiliated with or endorsed by Apple, Anthropic, GitHub, Microsoft,
  Zoom, Google, Cisco or Spotify, whose products it works alongside.

## Licence

MIT; see `LICENSE`. Third-party software and its licences are listed in `THIRD_PARTY_NOTICES.md`.
