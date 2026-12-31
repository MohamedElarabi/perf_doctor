# What was actually run

Every claim in the README that follows from a run is listed here with the command and
the result. Anything that was not run is listed too, plainly.

Environment: Dart SDK 3.9.2 (linux x64). Flutter 3.35.5 was obtained mid-build by cloning
the release tag and letting the tool bootstrap its own Dart SDK and engine artifacts, so
the runtime package could be compiled and tested. No Android SDK, no Xcode, no Linux
desktop toolchain (clang, ninja and GTK3 development headers are all absent and there is
no sudo), and Flutter web has no profile mode and does not serve the Dart VM service.

## Run and passing

| What | Command | Result |
|---|---|---|
| Package analyzes clean | `dart analyze lib bin test` | 0 errors, 0 warnings, 0 infos |
| Unit tests | `dart test` | 15 tests, all passed |
| Scan the example_app app | `dart run perf_doctor scan example` | 10 findings, 4 auto-fixable, every one with file:line |
| Fix dry run | `dart run perf_doctor fix <copy> --only MEM001,MEM003,PERF003,PERF004` | diff produced, source file byte-identical afterwards |
| Fix applied | `dart run perf_doctor fix <copy> --apply ...` | dispose() override added for 3 controllers, cacheWidth/cacheHeight 144 added, 9 `const` added, `MediaQuery.of().size` -> `MediaQuery.sizeOf()` |
| Re-scan after the fix | `dart run perf_doctor scan <copy>` | 8 findings, **0 fixable** - the fixable ones are gone, the ones needing a decision remain |
| Undo | `perf_doctor undo` | file restored to its pre-fix content |
| Config on the example | `dart run perf_doctor config <copy> --apply` | `minifyEnabled true` + `shrinkResources true` inserted at the right indent; 2 unused font families and 1 unused asset removed from pubspec.yaml |
| Size on a real APK | `dart run perf_doctor size --artifact LocalSend-1.19.1-android-arm64v8.apk` | measured, see below |
| Attach over the VM service | `dart --enable-vm-service=8182` + `perf_doctor measure --uri ws://127.0.0.1:8182/ws --seconds 4` | attached, read memory, allocation profile and the timeline from a live VM |
| Runtime package compiles | `flutter analyze` in `packages/perf_doctor_runtime` on Flutter 3.35.5 | 0 issues |
| Runtime package tests | `flutter test` | 2 widget tests pass: rebuild counts per widget, image cache fields, reset |
| Image downscaling | `perf_doctor config /tmp/imgdemo --images --apply` on a generated 4000x3000 PNG | 2,562,629 bytes -> 662,650 bytes (2048x1536), original kept in the backup, measured on the file afterwards |
| Inspector attribution parser | unit test on a fixture shaped like `getRootWidgetTree` output (not a capture from a running app) | first location per widget kept, framework widgets without a location skipped, unparsable input yields nothing |
| iOS release settings detected | `config` on a copy of the example with a hand-written `project.pbxproj`: one Release config missing the settings, one Debug config | `BUILD006` at line 7, Debug correctly ignored; adding the two settings makes it go quiet; no change is ever prepared for the pbxproj |
| Screen tracking | `flutter test` in `packages/perf_doctor_runtime` | two routes pushed through a real `NavigatorObserver`: sessions named `/` and `/details`, frames attributed to the screen on top (2 frames and 1 janky on `/`, 1 and 0 on `/details`), snapshot carries `screens` and `currentScreen` |
| Overlay | same test run | hidden by default (child only, no readout), visible after `PerfDoctor.toggleOverlay(true)`, gone again after toggling off, timer cancelled on dispose |
| New fix types on a real project | `perf_doctor fix --apply` on `example_app` | 25 findings / 17 auto-fixable before, **7 findings / 0 auto-fixable** after. The applied code: `dispose()` gained `filter.dispose();` and `filter.removeListener(_onFilterChanged);`, the cache gained `if (recent.length > 500) recent.remove(recent.keys.first);`, `shrinkWrap: true` was removed from the list inside `Expanded`, and `Opacity(opacity: 0.5, child: Container(color: Colors.blueGrey))` became `Container(color: Colors.blueGrey.withValues(alpha: 0.5))` |
| New rules on a real project | `scan` on `example_app` with a screen that uses a channel, sync I/O, http and initState work | 31 findings; `PERF008` at `orders_page.dart:63`, `PERF009` at :68, `PERF010` at :63, `NATIVE001` at :74, `NATIVE002` at :57 - each with the line it came from |
| Crash projection arithmetic | unit tests on a fixture snapshot | 3 visits at 2/4/6 MB with 100 MB RSS on a 2048 MB budget projects 4 MB per visit and 487 visits; a screen that shrank once is not projected; one visit is not enough; unknown RSS prints "unknown" |
| Disk walk | `flutter test` in `packages/perf_doctor_runtime` | real temp directory with a 3000-byte image, a 5000-byte database, a 1000-byte log and a 7000-byte download: categories and total (16000 bytes) correct, biggest file named, missing directory handled without an exception |
| Disk rules | `scan` on a fixture that uses `CacheManager(Config(...))` with `maxNrOfCacheObjects: null` and writes into `getApplicationDocumentsDirectory()` | `DISK001` on the cache manager line, `DISK002` on the write; the same code with a numeric `maxNrOfCacheObjects` produces no `DISK001` |
| The example app's Android project is current | `flutter create .` regenerated `android/` and `ios/` on Flutter 3.35.5. The manifest now uses the v2 embedding (`io.flutter.embedding.android.FlutterActivity`, `${applicationName}`) instead of the deleted v1 `FlutterApplication`, and `flutter build apk --release` gets past the embedding check | Before this, the hand-written `android/` folder had no `AndroidManifest.xml` and no Gradle settings, and a release build failed with "Build failed due to use of deleted Android v1 embedding" |
| The example app is valid Flutter | `flutter analyze lib` in `example_app` on Flutter 3.35.5 | 0 issues. It was not before: a `vsync: this` in a field initializer and an unused method were real errors, which the analyzer caught once a Flutter SDK was available |
| Size ranking | `size` on a synthetic APK holding three copies of a 10 MB `libapp.so` and a 500 KB GIF | the ABI cause ranks first with a 20 MB saving; the GIF cause sits below it and claims no saving until it is re-encoded. A test asserts this ordering so it cannot regress |
| Size units | `humanBytes` on 133,998,404 bytes | `134.0 MB`. Decimal units everywhere: 1 MB = 1,000,000 bytes, stated in the report. A test pins the value that was reported wrong |
| `size --fix` measured saving | `size --fix example_app` on a real 3.6 MB 3000x2000 JPEG | 3.6 MB -> 1.5 MB, 57%, produced by decoding, resizing and encoding the file in memory; dry run wrote nothing |
| `size --fix --write` and undo | same file, `--write`, then `perf_doctor undo` | file written (1,544,323 bytes), backup kept, undo restored the original byte count exactly. Backup now happens before the write, which a test covers |
| `size --fix --build` failure path | `--build` on this machine | exits 6, prints the build's own last lines ("No Android SDK found") and states that no saving is reported because nothing was measured |
| `size --fix --build` success path | not run | No Android SDK and only JDK 11 here, so a Flutter build cannot finish. The measurement half is exercised on artifacts the tool is handed; the build invocation itself is untested against a real SDK |
| Bilingual JSON | `scan --json`, `config --json`, `size --json` | every prose field is `{"en": ..., "ar": ...}` with real Arabic; machine facts (paths, byte counts, rule codes, category keys) stay plain. A test fails if Arabic equals English for a prose field |
| Suppression | inline `// perf_doctor:ignore MEM001` and `.perf_doctor/ignore` on the example app | 30 findings -> 29 with one inline comment, -> 26 with an ignore file, suppressed count reported, `--include-suppressed` restores 30. Tests cover both |
| SARIF | `scan --sarif` on the example app | SARIF 2.1.0 with 14 rules and 26 results, each carrying a rule id, a level and a physical location |
| `--new-only` | baseline on a copy, then one new undisposed controller added | full scan 31 findings, `--new-only` 1 finding, the new MEM001 |
| Undo conflict | fix --apply, then a human edit to a fixed file, then undo | exit 7, the conflicting file named, file left exactly as edited; after reverting the edit, undo restored. Test covers it |
| Config keeps assets | `config` on the example app with and without `--force` | default: 2 changes and a note naming 5 kept assets; `--force`: 3 changes |
| Baseline metadata | `baseline` on the example app | stored ruleset `perf_doctor-rules/2026-12-31.1`, flutter 3.35.5, dart 3.9.2, git commit when in a repo |
| Budget | `budget set p95FrameMs 16.7`, then `budget check` with no measurement | the metric reports `unknown` and the command exits 1 rather than passing it. `compare --fail-on-regression` with a budget in place used the threshold |
| `doctor` | run on this machine | dart and flutter ok, Android SDK missing (no ANDROID_HOME), java 11 reported, VM service untested without --uri; exit 1 on the missing SDK |
| `images` | run on the example app | 4 images, 3.6 MB on disk, 27.4 MB decoded, IMG001 on the 3000x2000 photo, projected saving 2.0 MB measured by re-encoding |
| `report` | `report --scan scan.json --size size.json --out ... --html ...` | report.md, report.ar.md, report.json and a single-file report.html written, 31 findings merged from both inputs |
| `dashboard` | run over the directory `report` wrote | 1 report read, ruleset and finding count listed |
| `native` | parsed a synthetic `dumpsys gfxinfo framestats` capture | frames parsed, p50/p95/worst reported, frames over the 16.7 ms budget counted. No real device capture was available, so the parser is proven on a synthetic file only |
| `watch` | against a live Dart VM service (`dart --enable-vm-service`) with a script that allocates | two samples, heap 166 MB -> 282 MB, LIVE002 raised with the growth and the threshold. No Flutter app, so no frame numbers |
| `memory` | same live VM | heap 20.7 MB -> 304.3 MB over 4 s, MEM101 raised, top growing classes listed. Controller counts come from the allocation profile, not from app instrumentation |
| `cpu` | same live VM started with `--profiler` | 880 samples over 3.4 s of VM time, hotspot at 63% and a native symbol at 20%, CPU001 raised. Without `--profiler` the VM answers "Profiler is disabled" and the report says so |
| `benchmark` | same live VM, 1 scenario x 2 repeats | two runs recorded with per-run frames, p95 and heap. Frames are 0 because a plain Dart VM draws none |
| `trace` | same live VM | honestly reports 0 frames and says there is nothing to attribute. The frame attribution path is untested without a Flutter app |
| `startup` | `startup` with no log and no URI | reports that no startup timing was measured and why, and lists the pre-first-frame work it found in the source |
| `network` | `network` with no requests file | reports that nothing was recorded and how to record it. The analysis path is proven on a fixture only |
| Runtime commands on a real Flutter profile build | not run | no Android SDK, no device, and web has no VM service. Every runtime number above comes from a plain Dart VM, which has a VM service but no frames |
| `size` on an `.ipa` | synthetic .ipa with app binary, frameworks, Assets.car, font | IPA breakdown, IOS001-IOS003 causes with the right byte counts. No real iOS build available here |
| Baseline written | `perf_doctor baseline` on a copy of the example | `.perf_doctor/baseline.json`, 20 issues over 3 files |
| Regression caught | added one screen with an undisposed controller and a `setState` in build, then `perf_doctor compare --fail-on-regression` | `MEM001: 1 -> 2`, `PERF001: 1 -> 2`, **exit 1** |
| Regression cleared | deleted that screen, same command | "No rule got worse since the baseline", **exit 0** |
| `prove`, end to end | `perf_doctor prove example_app --build "flutter build linux --profile" --launch /tmp/run_app.sh --seconds 2 --repeats 3 --max-fixes 1` | The app was built, launched six times unchanged in two control groups (1.76, 1.72, 1.71, 1.73, 5.51, 1.74 ms), floor 4.63 ms = 3 x the pooled standard deviation (1.54 ms), then one fix applied, rebuilt and measured: MEM001 control median 1.74 -> after 2.46 ms, delta +0.72 ms, inside the floor, reverted as "no measurable effect". 239 frames in the window. Exit 0 |
| The noise model, and the defect it replaced | the first `prove` capture used one control group of three launches and reported a 0.96 ms floor, then called a 1.1 ms difference "a regression, not noise" | that claim was not supportable: a missing dispose cannot slow frames by half, and the same machine's launches had already varied between 1.71 and 8.67 ms. The floor is now the larger of 3 x the pooled standard deviation of the control launches and the drift between two control groups, the launch count is printed beside it, and the "regression, not noise" sentence is gone |
| `prove` refuses an unmeasurable launch | same command with a launch script whose app cannot open a display | "The app did not print a VM service URI within 40s", followed by the app's own first error lines; no delta claimed, no fix kept |
| `prove` noise floor from two runs is coarse | `--repeats 2` on the same app | floor 0.17 ms from two nearly identical runs, after which a later launch measured 3.51 and 7.54 ms for two fixes and both were reported as "worse" and reverted. That run is why the metric moved to the median and the default to 3 repeats: a two-run floor under-estimates the real launch-to-launch spread |
| `size --compare` attribution | `size --compare demo-base.apk:demo-v2.apk` on two APKs built here from known inputs (3 x 1.5 MB added to libapp.so, a 2.4 MB audioplayers asset, a 900 KB font, one 310 KB asset removed) | 53.8 MB -> 61.3 MB, +7.5 MB, attributed as native libapp.so +4.5 MB (3 entries, 1.5 MB each), package assets: audioplayers +2.4 MB, fonts +900.0 KB, and the removed banner listed. Every number matches what was added, and nothing else appeared |
| `size --compare` on real third-party APKs | `size --compare multiapp.apk:localsend.apk` | ran and attributed both directions on two unrelated released APKs (different apps, so the delta is meaningless; it proves the parser and the family grouping on real archives) |
| `patch` writes an applicable diff | `perf_doctor patch example_app`, then `git apply --check` and `git apply` in a fresh git copy of the project | one proposal (PERF009, network call without a timeout) written to `.perf_doctor/patches/PERF009-orders_page-72.patch`; `git apply --check` passed, `git apply` added the timeout argument to `lib/orders_page.dart:72`. The tool itself applied nothing |
| `patch` never applies | `patch example_app` twice | source files byte-identical before and after both runs; only files under `.perf_doctor/patches/` written |
| `pr-comment` with no baseline | `perf_doctor pr-comment example_app --scan scan.json --size-compare size-compare.json` | comment rendered with "Against the baseline: not measured" plus how to turn it on, a size table, and a footer naming the four metrics that did not run |
| `pr-comment` with a baseline and a new screen | baseline taken, then `lib/legacy_page.dart` added with an undisposed controller and a list built in `build` | "2 rule(s) got worse, +2 finding(s)" with `MEM001 2 -> 3` and `MEM004 2 -> 3` |
| `pr-comment` budget section | `budget set p95FrameMs 16` and `startupMs 800`, no measurement supplied | both rows print "not measured" / "unknown", with the line "Unknown is not a pass" |
| Noise floor on repeated runs | `compare --before bench-a.json --after bench-b.json --fail-on-regression` on two benchmark files of the same scenario (16.2/16.9/16.4 vs 16.5/17.1/16.6 ms p95) | median 16.40 -> 16.60 ms, noise floor 0.70 ms, verdict "no measurable change", **exit 0**: a 0.2 ms difference does not fail a build |
| Noise floor fails a real regression | same command, after file 24.0/24.3/24.1 ms | median 16.40 -> 24.10 ms, floor 0.70 ms, verdict "regression", **exit 1** with the reason printed |
| `session record` + `analyze` | recorded the example app on Linux desktop while it navigated `/` -> `/orders` | 40 samples over 16s at 400ms, 300 frames, 2 screens, 1 request, 0 exceptions; per-screen table showed `/` 300 frames / 3 late / median 4.99 ms / worst 43.09 ms and `/orders` 0 frames (a static screen draws nothing), printed rather than dropped |
| Flutter errors reach the session | `FlutterError.onError` wrapper added to the runtime helper, `flutter analyze` clean | errors are captured with screen and timestamp and the previous handler still runs. No real exception was raised in the recorded journey, so the capture path is compiled and unit-shaped but not observed on screen |
| `isolate` on a real VM | `dart --enable-vm-service=8182` running a program with one long-lived worker, `perf_doctor isolate --uri ws://127.0.0.1:8182/ws /tmp/vmiso` | 2 isolates (main 7.2 MB, worker 7.2 MB), 5 isolate call sites found in source. Message-passing cost is not reported, and the report says the VM does not expose it |
| `symbols` on a real symbol file | `flutter build linux --release --obfuscate --split-debug-info=/tmp/symout`, then `perf_doctor symbols --file app.linux-x64.symbols --stack crash.txt` | ELF parsed (elf64 little-endian, 12,574 functions); 3 of 4 addresses resolved to real names, the planted `0xdead` reported as not in the file (SYM001) |
| `native` on a Perfetto JSON trace | `perf_doctor native --file trace.json` on a Chrome-format trace with 240 Frame slices written here | 240 frames, p50 7.00 ms, p95 28.00 ms, worst 28.00 ms, 24 over budget, slice totals for Frame/BUILD/RASTER. The trace is synthetic: no device produced it |
| `native` on a binary Perfetto trace | `perf_doctor native --file trace.perfetto-trace` on a 14-byte protobuf header | format detected as protobuf, zero frames claimed, and the `perfetto --txt` conversion printed. Nothing is guessed from a binary trace |
| Custom rules | `.perf_doctor/rules.json` with two rules (`print(`, raw `Color(0x`) against a fixture project | both fired at the right lines; `debugPrint` did not match the print rule; a rule with a broken regex is skipped and the reason is printed |
| `devices` | two real `measure` runs of the example app, labelled honestly as run 1 and run 2 of the same machine | side-by-side table rendered; the spread finding did not fire because the runs were close (0.2 ms p95 both). Two real devices have never been measured |
| `crashes` | a three-crash fixture against a real scan of the example app | 2 correlated (home_page.dart:64 frame -> MEM001 at home_page.dart:19; orders_page.dart:31 -> MEM001 at :16), the RenderFlex crash correctly unmatched, crashes by screen counted 41/7/3 |
| `network --privacy` | a requests file with a token, an email in the query, headers and a body | output kept scheme, host, method, ms, bytes, screen; the token, email, path and body are absent from the output. Repeat grouping switched to a path hash so two different paths on one host are not counted as repeats |
| Device tiers | `budget set p95FrameMs 30`, then `budget check --measure measure.json --device flagship` | the flagship tier supplied 8.3 ms frame, 1% jank and 800 ms startup, the explicit 30 ms in the budget file won for p95, and the unmeasured startup metric reported "not measured / unknown" with exit 1 |
| History in the dashboard | three real `size` reports of three APKs plus a scan report, stored with staggered timestamps | install-size series 51.4 MB -> 44.7 MB across 3 builds; finding counts are only compared within one command, which a fix in this run enforces |
| The composite action's steps | run as plain shell commands against this repository with the same arguments the action passes | scan, compare, size --compare, pr-comment all produced the outputs above. `action.yml` and the workflow YAML parse and the step logic was executed, but nothing has run on a GitHub runner |

### The real APK measurement

`LocalSend-1.19.1-android-arm64v8.apk`, 46,890,169 bytes (a third-party open-source
Flutter app, downloaded from its GitHub release - nothing was built here):

| Part | Size | Share |
|---|---|---|
| native libs | 41.1 MB | 91.8% |
| code (dex) | 3.0 MB | 6.8% |
| flutter runtime assets | 2.8 MB | 6.3% |
| manifest + resource table | 566.8 KB | 1.2% |
| android resources | 395.7 KB | 0.9% |
| app assets | 150.8 KB | 0.3% |
| app fonts | 44.4 KB | 0.1% |

Largest entries: `lib/arm64-v8a/librust_lib_localsend_app.so` 15.9 MB,
`lib/arm64-v8a/libapp.so` 14.3 MB, `lib/arm64-v8a/libflutter.so` 10.8 MB.
The report also flagged the fonts (2.7 MB, mostly the bundled Ubuntu family) - a finding
that comes straight out of the entries, not out of a guess.

### The VM measurement

Attached to a plain Dart VM (not Flutter) running a small allocating program that emits
`Flutter.Frame`-shaped timeline events, to exercise the real attach path end to end:

- heap 5.8 MB -> 6.0 MB over a 4 second window (delta 211 KB), RSS 159.9 MB
- biggest holders: `_List` 1.2 MB / 16,616 instances, `Function` 864 KB / 6,915,
  `_OneByteString` 480 KB / 12,427
- 80 frame events read from the live timeline; jank, p50 and p95 computed from them

The frame **values** there are synthetic: they came from a Dart program emitting events
with those names, not from a Flutter renderer. What that run proves is the attach, the
timeline read, the parsing and the arithmetic over the wire. It does not prove anything
about a Flutter frame.

### What compiling the runtime package caught

Three real defects that reading the code would not have found: the
`debugOnRebuildDirtyWidget` callback takes `(Element, bool)`, not `(Element)`;
`BindingBase.registerServiceExtension` is protected, so the extension is registered through
`dart:developer` instead; and `WidgetInspectorService.getCreationLocation` no longer exists
in 3.35.5, so per-widget file:line is not claimed. A fourth came from the test framework:
starting the collector without stopping it trips Flutter's own debug-variable invariant,
which is exactly the contract the package documents.

## Not run, and why

| Not verified | Why |
|---|---|
| The example app running on a device | Flutter 3.35.5 is available, but there is no device to run it on: no Android SDK, no iOS, and the Linux desktop target needs clang, ninja and GTK3 development headers that are not installed and cannot be installed without root. |
| An APK built from `example_app` | `flutter build apk --release` in `example_app` gets through project setup and stops at `[!] No Android SDK found. Try setting the ANDROID_HOME environment variable.` That is as far as this machine goes: no Android SDK, and only JDK 11, while the generated Android Gradle Plugin 8.9.1 wants JDK 17 or newer. So the app's source and platform project are checked (`flutter analyze` clean, v2 embedding, no v1 `FlutterApplication`), but no APK has been produced from it here. |
| The `const` whitelist compiled against Flutter | No Flutter SDK to compile with. It was instead checked against the Flutter 3.35.5 framework source (the `packages/flutter/lib` tree from the release tarball): 54 candidate classes, 49 confirmed to declare a const constructor, and 5 removed because they do not - `Container`, `ConstrainedBox`, `AppBar` (no const constructor at all) and the abstract `EdgeInsets` / `BorderRadius` (only their named constructors are const), plus `BorderRadius.circular`, which is not const either. Before that check the fixer would have written `const AppBar(...)` and broken the build. |
| A real Flutter profile build measured | No runnable Flutter target exists here (see above). Flutter web is the only reachable target and it is not usable for this: web has no profile mode, and a web app does not serve the Dart VM service that `measure` speaks. `measure` was exercised against a plain Dart VM instead. This is the one step that has to run on a machine with a phone or an emulator attached. |
| The overlay on a real device | Widget tests only; no screenshot exists and none is claimed. |
| The disk report from a real app | The walker is tested on a real temporary directory, but no app has ever called it on a device, so no real cache or documents directory has been measured. |
| A crash projection from a real app | The arithmetic is tested against fixtures only. No Flutter app runs here, so no projection has ever been produced from a real session; the input it needs (per-visit memory deltas) has never been collected from a device. |
| Rebuild counts and image cache read over the wire from a running app | The runtime package now exists, compiles and passes widget tests, but nothing has run on a device, so the extension has never been called over a real VM service by a real app. `measure` still reports the extension as missing when an app does not register it. |
| An APK or AAB built from a project here | No Android SDK. The size numbers above come from a released APK built elsewhere. |
| iOS release settings applied | Not implemented by design: reported, never edited. |
| A Perfetto trace from a real device | None exists on this box and none could be produced: the parser is proven on a JSON trace written here, and a binary trace is refused by design. |
| A real crash export | The fixture is hand-written. No Crashlytics, Sentry or Play Console export was available, so the correlation arithmetic is proven and the format's fit to a real export is not. |
| Two real devices | One machine, two runs. The `devices` command has never compared a phone against another phone. |
| An iOS `.symbols` file | It is Mach-O, not ELF; the reader says so instead of returning wrong names. |
| A custom rule written in Dart by someone else | The `CustomRule` interface is compiled and used by the built-in declarative rules, but no third-party rule has been loaded through the programmatic path. |
| The GitHub Action on a real pull request | The steps were run here as shell commands and produced the comment, but no GitHub runner, no `gh`, no token and no pull request exist on this box. The YAML is unexercised by GitHub itself. |
| `prove` on Android or iOS | No Android SDK, no device, no iOS toolchain. The measurement path is the same code, but it has only ever run against a Flutter Linux desktop profile build under Xvfb. |
| `prove` with a build that takes minutes | The builds here take 25 s. Nothing about a slower build is different in the code, but it has not been run. |
| A patch for every non-fixable finding | Only three shapes are proposed (network call without a timeout, unbounded cache, listener removal). The rest are reported without a diff on purpose. |
