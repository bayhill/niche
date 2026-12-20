# Reading the build-watch plugin for a review

Read `.claude/rules/build-watch.md` at head first. CI does not run the plugin's tests, so the review does:
`claude plugin test Tools/build-watch`, from the repo root. It needs Claude Code 2.1.335 or later
(`claude --version`); on an older one, report the tests as not run, not as failing.

- **Every change to `hooks/register.tsx` comes with a test** in `tests/`.
- **Command classification is where most findings have been.** (#21, #32, #34, #35) When the change touches how a
  command is recognised (a build, its platform, its kind, the Simulator, sent off or waited for), write a table of
  probe commands and run them: a throwaway test under `tests/` that calls the function on each, removed afterwards.
  Report observed results, as a table of command, got, should be. Probe both ways, commands that should match and
  commands that should not:
  - the tool's name inside single quotes, double quotes, a heredoc, a comment (`# build & install`);
  - a path or log file that contains it (`/tmp/gradlew.log`), another tool reading about it (`grep 'run-ios' docs`);
  - chained steps (`&&`, `||`, `;`, `|`) where a different step holds the flag being looked for;
  - a step sent off with `&`, a group sent off (`( … ) &`, `{ …; } &`), `nohup`, `disown`, and `wait` bringing it
    back; `&` that sends nothing off (`2>&1`, `<&-`, `"Tom & Jerry"`);
  - a backslash line continuation; a brace list or `$( … )` inside a step;
  - near misses of the task itself (`./gradlew clean`, `--stop`, `make lint`, `--list-devices`).
  A flag or platform is read from the build's own step (`buildStep`), never from the whole command.
- **A wrong kind poisons the history.** A time saved under the wrong kind or platform skews every later estimate;
  stored times that became wrong get a new key version, not a clean-up.
- **One vocabulary** for the same thing in the plugin and in Niche ("of about", "of maybe"). (#27)
- **Hotkeys and prompts.** A key that sends a prompt into the session by accident; a request answered without its
  limit being checked where it arrives. (#7)
- **The contract.** A new field in `Sources/PhonesModule/Contract.swift` is optional, both sides and both sides'
  tests change, and the header comment of `Contract.swift` lists the addition. (#27, #35)
- **Packaging.** `scripts/bundle.sh` copies this whole folder into the app and removes only the paths on the `rm -rf`
  line under its BuildWatchPlugin block. Any other new file ships to users and changes the plugin's version hash.
- **The bridge plugin** (`Support/ClaudePlugin`): a change needs a new version in
  `plugins/niche-bridge/.claude-plugin/plugin.json`, or Claude Code before 2.1.339 keeps running its cached copy
  (Niche refreshes the installed folder itself, `ClaudePluginInstaller.prepare`); its script is quick, since it
  runs on every hook event. (#21)
