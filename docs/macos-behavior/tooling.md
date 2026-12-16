# Tooling: building, signing, launching and probes

macOS and toolchain facts behind the scripts in `scripts/`, and the measurements that set their defaults.

## Building

- `build-app.sh` checks for Swift 6.2 first. The sources use `isolated deinit`, and an older toolchain fails deep inside the build with an unhelpful parse error.
- `build-app.sh` deletes `dist/Stagehand.app` before assembling it, so files removed from the source tree are not signed into the new build.
- SwiftPM keeps local and debug symbols in release executables. `build-app.sh` runs `strip -x` because they add nothing to the installed app.
- `Resources/Info.plist` is a template. `build-app.sh` stamps the bundle's copy with `git describe` and the commit count, so a running build can be matched to a commit. A checkout without git history keeps the template values.
- `check-staged-build.sh` builds a `git checkout-index` copy, so a missing file or an unstaged companion edit cannot make a commit look green.
- `find-dead-code.sh`: SwiftPM writes the index store to `<scratch>/out` whatever `-index-store-path` says, so Periphery reads it from there.

## Signing

- The Accessibility grant follows the code signature. An ad-hoc signature changes on every build, so macOS asks for Accessibility again after each one.
- A self-signed identity from `create-signing-identity.sh` keeps the same designated requirement for ten years. An Apple Development certificate changes when Apple reissues it.
- `security find-identity -v` lists only identities trusted for the policy. Without `-v` it also lists ones marked `CSSMERR_TP_NOT_TRUSTED`, which is how `create-signing-identity.sh` finishes a run whose trust prompt was not answered.
- Trusting the certificate changes keychain trust settings, so macOS asks for the login password.
- The keychain imports only the older PKCS#12 algorithms (`PBE-SHA1-3DES`, SHA-1 MAC).
- The key is imported without `-T /usr/bin/codesign`. With it, any process could sign as Stagehand without a keychain prompt (removed in bb3deb4, after the 2026-11-22 security audit).
- `security import` takes the PKCS#12 password only as an argument (`-P`); there is no other non-interactive way. `openssl` reads it from the environment instead.
- `build-app.sh` signs with Hardened Runtime, so injected libraries and debuggers cannot borrow the Accessibility grant.

## Launching

- The runners launch the app through LaunchServices (`/usr/bin/open`). Running the executable from a shell makes macOS check the terminal's Accessibility permission instead of Stagehand's. `BENCHMARK_LAUNCH=direct` exists only for the tests' stub app.
- `open -W` has no timeout of its own, so the runners start it in the background and watch it (`wait_for_exit_or_deadline`).
- `open` is called by path: a same-user process can change `PATH` with `launchctl setenv` (bb3deb4).
- `pgrep -f` matches whole command lines, including a shell command that contains the app path, which made "Quit Stagehand first" appear with nothing running. The patterns are matched literally (`extended_regex_literal`).
- An app launched through LaunchServices does not show its `NSLog` output in `log show`.

## Benchmarks and results

- Results are saved under `~/Library/Application Support/Stagehand/Benchmarks`, not `~/Library/Logs`: cleaners such as Mole delete that folder and saved baselines with it.
- Single benchmark runs vary by 10 to 30 percent, so `BENCHMARK_REPEAT` defaults to 3 (af1c28e).
- The `-stacking` mode polls the window list every 4 ms. Builds before the separate WindowServer connection froze the main thread for about 500 ms at the start of motion in most busy runs, so latency and stalls from their stacking runs are not comparable.
- `compare-benchmarks.py` refuses runs whose median start load differs by more than `LOAD_TOLERANCE` (2.0). In T4's first comparison (median load 8 against 11) freezes looked 2 to 9 ms worse and the difference vanished at equal load.
- The build a result belongs to is read from `raw.json`'s `build` block, written by the binary that ran: the runner's checkout may not have built it (`Run.build`).
- `SETTINGS_ASSUMED_FOR_OLDER_RESULTS` holds the values runs had before those settings were saved.

## Diagnostic log analysis

- Archive `stagehand.1.log` is the newest; one change can span two files, so `default_log_paths` reads the oldest archive first.
- The watchdog has one outstanding post at a time, so within a session earlier changes cannot contain a post or any later one (`stall_steps`).
- `main_thread_stall` activity labels are grouped without their sample count or pid, so one call groups across apps.
- A superseded slide carries the same cost fields as `change_completed`; before `change_ended` existed it was logged as `change_completed`.
- In logs from before gesture IDs, a swipe's action is the next action queued after its start.
- A stall with main-thread CPU under a tenth of the wait (`STARVED_CPU_FRACTION`) while the 1-minute load is at least the CPU count was waiting for a CPU, not for another app.

## Probes

- `AcceptanceProbe --busy` loads its main thread like Chrome or an Electron app: 6 ms of work every frame at 60 fps and 150 ms on each activation, so Accessibility replies wait.
- `AcceptanceProbe --hangable`: the signal handlers run on their own dispatch queue, so SIGUSR2 can release the hold while the main thread is blocked. `HangSwitch.longestHold` (90 s) and the 180 s lifetime keep a dead runner from leaving a probe stuck.
- `DiscoveryProbe` shows its window 700 ms after launch, after the workspace launch and activation notifications.
- `DiscoveryProbe --settling-window`: `AXWindowCreated` arrives before an app's final window geometry. The 1×1 window stays ineligible through the first scan, then sends only a resize.
- `DiscoveryProbe --standalone-dialog` reproduces an app-modal alert with no other window, like Xcode's component installer after a macOS update (2ef388d).
- The probes ignore arguments that do not start with `--`, such as AppKit's `-Key value` defaults arguments, and refuse unknown `--` options.
