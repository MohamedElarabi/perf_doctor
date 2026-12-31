# perf_doctor

Finds Flutter performance problems, **fixes the ones it can prove**, and measures the
difference. Arabic and English output, `file:line` addresses, MIT.

DevTools shows you a graph. This applies the fix and gives you a number.

## Install it today (nothing is published yet)

Unzip the package anywhere and run it from there against any project. No publish, no
dependency to add:

```bash
cd perf_doctor
dart pub get
dart run perf_doctor scan /path/to/your/app
```

That is the whole setup. What each command needs from you:

| Command | Needs a build? |
| --- | --- |
| `scan`, `fix`, `undo`, `config`, `baseline`, `compare` | No. They read the source tree. Nothing to build, nothing to run. |
| `measure` | Yes: a **profile** build of *your* app running, plus the VM service URI it prints. |
| `size` | Yes: an APK or AAB **you** build (`flutter build apk --release`). The tool never builds for you. |

So the first thing you do on a new project is `scan`, and it works before the project has
ever compiled.

If you would rather keep it inside your project, use a path dependency:

```yaml
dev_dependencies:
  perf_doctor:
    path: ../perf_doctor
```

```bash
flutter pub get
dart run perf_doctor scan .
dart run perf_doctor fix . --apply
dart run perf_doctor undo .            # every command takes the project path
```

Run those with the `dart` that ships with Flutter (the one `flutter --version` reports),
not a separate standalone Dart SDK. A standalone SDK cannot resolve `flutter_test`, so
`dart run` inside a Flutter app fails with a version-solving error instead of scanning.

The bundled demo is the same thing:

```bash
cd perf_doctor/example_app
flutter pub get
dart run perf_doctor scan .
```

`example_app` exists to be scanned: it holds the mistakes this tool looks for. You do not
need to build it, and building it is not a shortcut to an APK - for `size`, build your own
app with `flutter build apk --release` and point `size` at the file that produces.

## Once it is published

```bash
dart pub add --dev perf_doctor
# or: flutter pub add --dev perf_doctor
```

## The commands

Static, no build and no device:

```bash
dart run perf_doctor scan   [path]              # what is wrong, with file:line
dart run perf_doctor fix    [path] --apply      # fix it, with a backup and a diff
dart run perf_doctor undo   [path]              # put it back (refuses if you edited since)
dart run perf_doctor config [path] --apply      # release settings; --force to delete assets
dart run perf_doctor images [path]              # oversized, duplicates, format, cache pressure
dart run perf_doctor size --fix [path] --write  # shrink the images, measured
dart run perf_doctor doctor                     # can this machine run what
```

Against a built artifact:

```bash
dart run perf_doctor size --artifact app.apk     # ranked by impact; also .aab and .ipa
dart run perf_doctor size --fix . --build        # build split-per-abi and measure the delta
```

Against a running profile build (`flutter run --profile` prints the URI):

```bash
dart run perf_doctor measure  --uri URI --seconds 20   # frames, memory, projection
dart run perf_doctor watch    --uri URI                # live: warns on jank and growth
dart run perf_doctor trace    --uri URI                # which phase owned the late frame
dart run perf_doctor memory   --uri URI                # heap growth, controllers still held
dart run perf_doctor cpu      --uri URI [--deep]       # hotspots; --deep samples longer
dart run perf_doctor network  --requests req.json      # latency, payload, repeats
dart run perf_doctor startup  . --log startup.json     # cold/warm, TTFF, what runs first
dart run perf_doctor benchmark --uri URI --scenarios s.json --repeats 3
```

CI and history:

```bash
dart run perf_doctor baseline [path]                    # + flutter/dart/git/ruleset/mode
dart run perf_doctor compare  [path] --fail-on-regression
dart run perf_doctor budget set p95FrameMs 16.7
dart run perf_doctor budget check --measure m.json --size s.json
dart run perf_doctor report --scan s.json --size z.json --out reports/ --html reports/r.html
dart run perf_doctor dashboard reports/                 # trends across stored reports
dart run perf_doctor native --file gfxinfo.txt          # parse a capture you already have
dart run perf_doctor pr-comment --scan s.json --out comment.md   # the PR comment, as markdown
dart run perf_doctor session record --uri URI --name "checkout" --seconds 20 --out s.json
dart run perf_doctor session analyze s.json           # one journey on one timeline
dart run perf_doctor isolate --uri URI .              # what runs off the main isolate
dart run perf_doctor symbols --file app.symbols --stack crash.txt
dart run perf_doctor devices --files a.json,b.json --labels "Pixel 4a","Pixel 8"
dart run perf_doctor crashes --scan s.json --crashes crash.json
dart run perf_doctor native --file trace.json          # Perfetto JSON trace, or gfxinfo
```

Proving a fix instead of claiming one, and the two things that need a decision:

```bash
# applies one fix at a time, measures both sides, and refuses to claim a delta
# smaller than the noise it measured on the unchanged app
dart run perf_doctor prove . --build "flutter build apk --profile" --launch "./run.sh" --repeats 3

dart run perf_doctor size --compare old.apk:new.apk     # what grew, and which family owns it
dart run perf_doctor patch .                            # unified diffs fix will not apply
```

## What every command promises

- **One schema.** Every command emits the same finding: `id`, `type`, `severity`,
  `confidence`, `location {file, line}`, `evidence`, `possibleCause`, `recommendation`,
  `fixAvailable`. One renderer turns that into markdown (English and Arabic), JSON and
  SARIF. No command formats its own output.
- **Confidence is stated.** A rule that reasons from a name or a whitelist says `likely`;
  only a rule that proves the problem from the syntax tree says `proven`.
- **Suppression is explicit.** `// perf_doctor:ignore MEM001` on the line, or a
  `.perf_doctor/ignore` file. Suppressed findings are counted in the report, never
  silently dropped.
- **SARIF for code scanning.** `scan --sarif` writes 2.1.0 with locations and rule ids.
- **`--new-only`** shows only what the baseline does not already know.
- **Undo refuses to destroy work.** Every written file is hashed into the backup
  manifest; if a file changed after the fix, `undo` prints the conflicts and touches
  nothing.
- **Deleting assets needs a decision.** A code search cannot see runtime paths, generated
  code, JSON config or remote flags, so unreferenced assets are reported and kept.
  `--force` or `.perf_doctor/allow-delete` is the explicit yes.
- **Comparisons know when they are not like-for-like.** The baseline stores Flutter,
  Dart, git commit, build mode, ruleset version and time; `compare` says when the
  toolchain or ruleset moved.
- **A budget decides, not a difference.** `.perf_doctor/budget` holds thresholds; with one
  present, `--fail-on-regression` fails on a crossed threshold, and an unmeasured metric
  reports `unknown` rather than passing.
- **Bilingual JSON.** Every human-readable string is `{"en": ..., "ar": ...}`; machine
  facts stay plain. `--lang` affects the printed report only.
- **Deep mode is opt-in and says so.** `--deep` on `measure`, `cpu` and `watch` costs the
  app time, and the report says the measurement changed the thing it measured.

## What it does

### 1. `scan` - what is wrong, and where

| Code | What it finds |
|---|---|
| MEM001 | A controller, focus node, timer or subscription created and never disposed |
| MEM002 | `addListener` with no matching `removeListener` |
| MEM003 | `Image.asset/file/network/memory` decoded at full size |
| MEM004 | A map or list that is written to and never trimmed |
| PERF001 | `setState` inside `build` |
| PERF002 | `jsonDecode`, `sort`, file or network work inside `build`, and `await` there |
| PERF003 | A widget that can be `const` |
| PERF004 | `MediaQuery.of(context)` where one field is read |
| PERF005 | `ListView(children: [...])` or a huge `Column` built eagerly |
| PERF006 | `shrinkWrap: true` on a scrollable |
| PERF007 | `Opacity` forcing an offscreen layer |
| BUILD001 | Release build without `minifyEnabled` / `shrinkResources` |
| BUILD002 | A font family in `pubspec.yaml` no code uses |
| BUILD003 | An asset file in `pubspec.yaml` no code references |
| BUILD004 | An asset directory holding files no code references |
| BUILD005 | An image asset larger than it needs to be |
| PERF008 | Synchronous file I/O on the UI isolate |
| PERF009 | Network call with no timeout |
| PERF010 | Parsing, file or network work in `initState` |
| NATIVE001 | `invokeMethod` called from `build` or `initState` |
| NATIVE002 | Method, event and message channels the app opens |
| DISK001 | Cache manager configured without a size bound |
| DISK002 | File written to the documents directory that belongs in cache |
| BUILD006 | iOS Release configuration that does not strip symbols |

### 2. `fix` - the repair, not the advice

Auto-fixed: `MEM001`, `MEM002` (named callbacks), `MEM003`, `MEM004`, `PERF003`,
`PERF004`, `PERF006` (when the parent bounds the height), `PERF007` (when it wraps a
plain colour), `BUILD001`, `BUILD002`, `BUILD003`.

Left to you, with the reason printed: everything that needs a product decision or a
logic rewrite - `setState` in build, heavy work in build, an inline listener closure the
fixer cannot name, an eager `ListView(children:)`, an `Opacity` around anything other
than a plain colour, a `shrinkWrap` with nothing bounding the height.

Safety, because it edits real code:

- `fix` is a **dry run** unless you pass `--apply`.
- Before writing, it copies every file it will touch into `.perf_doctor/backup-<stamp>/`.
- It prints a **unified diff per file**.
- After writing it re-parses every changed file, and if `dart` is available it compares
  analyzer error counts before and after; if either got worse it **rolls everything back**.
- `perf_doctor undo` restores the newest backup in one command.
- It refuses to guess: an image whose drawn size is not a literal, a listener whose
  callback it cannot name, a cache whose bound is a product decision - all reported,
  never touched.

### 3. `config` - release settings and dead weight

- Enables `minifyEnabled` and `shrinkResources` (Groovy and Kotlin DSL).
- Adds `scripts/build_release.sh` with `--obfuscate --split-debug-info --tree-shake-icons`.
- Removes font families and single-file assets that no Dart code references, moving the
  files to `.perf_doctor/removed/` rather than deleting them.
- `--images` downscales oversized images (lossy, opt-in, original kept in the backup).

### 3b. Per-screen numbers, and an overlay

The runtime half carries a `NavigatorObserver`, so a frame and a rebuild are attributed to
the screen that was on top, with no per-screen wiring:

```dart
PerfDoctor.start();
MaterialApp(
  navigatorObservers: [PerfDoctor.navigatorObserver],
  builder: (context, child) => PerfDoctorOverlay(child: child ?? const SizedBox()),
  ...
)
```

`measure` then prints a per-screen table, and a projection: seconds on screen, frames, janky frames, average
build, rebuilds, and the memory delta across that screen's lifetime. The overlay shows the
live numbers for the current screen (frames, jank, build and raster p95, RSS, image cache,
rebuilds here); it is hidden until `PerfDoctor.toggleOverlay()` or
`ext.perf_doctor.overlay` with `enabled=true`, and it is gone in release along with
everything else in that package.

### 3d. Install size is not app-data size

An app that installs at 39 MB can show 300 MB of app data two days later. Those are two
different numbers: the install is the APK/IPA the store put there, and the growth is files
the app wrote afterwards - caches, downloads, logs, databases.

The runtime half walks the directories the app hands it (`PerfDoctor.start(diskDirs: [...])`,
or `PerfDoctor.measureDisk()` later) and reports bytes by category - images, databases, logs
and text, cache files, downloads, temp, everything else - plus the biggest files by name and
the growth per category since the run started. No plugin is added for this: on Android and
iOS `Directory.systemTemp` is the app's cache directory, and any other directory has to be
named by the app, which is the honest boundary.

### 3c. Where it will die, projected

From the per-screen sessions, `measure` finds screens whose memory grew on **every** visit,
takes the average growth per visit, and projects how many visits fit in a stated device
memory budget (`--device-memory-mb`, default 2048):

```
| Screen   | Visits measured | Growth per visit | Visits before it runs out |
| /orders  | 3               | 4.0 MB           | 487                       |
- /orders: assumes a 2048 MB device memory budget and that the growth stays linear;
  it is a projection from measured growth, not a guarantee.
```

That last line is printed with every projection on purpose. It is arithmetic on numbers
the tool measured plus one assumption it states; it is not a promise about a real device,
and the report never presents it as one.

### 4. `measure` - attach to a running build over the VM service

```bash
flutter run --profile            # prints something like ws://127.0.0.1:52713/AbCdEf123=/ws
dart run perf_doctor measure --uri ws://127.0.0.1:52713/AbCdEf123=/ws --seconds 20
```

Use the URI from the run you are measuring: the port and the token change every time the
app starts, and an old one will not connect. That line is an example, not something to
paste - `PORT` and `AbCdEf123=` are placeholders. If you paste a placeholder, `measure`
says so instead of throwing a parse error.

Reads, from the same channel DevTools uses:

- frame build and raster times, jank frames, p50/p95, worst frame
- heap and external memory before/after, process RSS
- the biggest class holders from the allocation profile
- `ext.perf_doctor.snapshot` if the app registers the runtime helper

**It says which build it measured.** If the VM reports asserts enabled, that is a debug
build and the report carries a warning that Flutter's own docs say debug timings are not
indicative. Numbers are never presented as profile numbers when they are not.

### 5. `size` - what a real APK or AAB is made of, ranked by what it would save

```bash
dart run perf_doctor size --artifact build/app/outputs/flutter-apk/app-release.apk
```

Reads the built zip and reports per-category bytes (native libs, dex, Flutter assets,
app assets, fonts, resources) and the largest entries. Above that table it prints
**Ranked by impact**: one row per cause, ordered by what removing it would save, so a
500 KB image can never sit above 40 MB of the same library shipped three times.

| Cause | At stake | Saving |
| --- | --- | --- |
| The same native libraries are shipped in 3 ABIs | 70.5 MB | 45.5 MB |
| x86 libraries are in the build | 24.5 MB | 24.5 MB |
| Fonts take 800 KB | 800 KB | not claimed before it is built |

The saving is only a number when it follows from the artifact itself. Where it needs a
rebuild or a re-encode that has not happened yet, the cell says so instead of guessing.

Sizes are decimal: 1 MB = 1,000,000 bytes, the same number you get dividing the byte
count by a million. `--json` carries `totalBytes` and `contentBytes` (before zip
compression) so nothing has to be re-derived.

### 5a. `size --fix` - the fixes, run rather than suggested

```bash
dart run perf_doctor size --fix .                       # dry run: what would shrink
dart run perf_doctor size --fix . --write               # do it, with a backup and undo
dart run perf_doctor size --fix . --build --artifact build/app/outputs/flutter-apk/app-release.apk
```

`--fix` rewrites oversized images in `assets/` and `images/` (PNG, JPEG, animated GIF),
downscaling to `--max-side` and re-encoding. The saving it prints is measured: each file
is decoded, resized and encoded in memory, and the byte count it reports is the one it
would write. Nothing is written without `--write`, and what is written is backed up under
`.perf_doctor/`, so `perf_doctor undo .` puts the originals back byte for byte.

`--build` goes after the big one. It runs `flutter build apk --release --split-per-abi`
(or `--bundle` for an app bundle, or your own `--target-platform`) in the project, then
measures the files that build produced and prints before and after with the real delta:

```
| Artifact | On disk |
| app-release.apk (before) | 71.8 MB |
| app-arm64-v8a-release.apk | 26.3 MB |
| app-armeabi-v7a-release.apk | 24.1 MB |
```

If Flutter is not on PATH, if there is no Android SDK, or if the build fails, it prints
the build's own last lines and stops: no saving is reported, because nothing was measured.

Two things stay as commands rather than fixes, because they need Python tooling: font
subsetting (`pyftsubset`) and ONNX int8 quantization. The report says that plainly and
gives each one the number it is aiming at.

### 6. `baseline` and `compare` - a budget CI can enforce

```bash
dart run perf_doctor baseline                     # stores .perf_doctor/baseline.json
# ... later, in CI ...
dart run perf_doctor compare --fail-on-regression  # exit 1 when any rule got worse
```

`compare` also takes two files: `--before a.json --after b.json`, for a before/after of a
fix, or of a `measure` run. See `doc/CI.md` for the GitHub Actions job.

### 6b. A gate that does not fail on noise

```bash
dart run perf_doctor compare --before bench-a.json --after bench-b.json --fail-on-regression
```

```
| Metric | Before (median) | After (median) | Noise floor | Verdict |
|---|---|---|---|---|
| home p95Ms | 16.40 | 16.60 | 0.70 | no measurable change |
```

When both files carry repeated runs, the spread across those runs is the floor, and a delta
inside it never fails the build. A gate that fails on 0.2 ms is a gate people turn off. The
same rule is what `prove` uses for its verdicts; the report prints the floor so a reader can
judge the claim instead of trusting it.

### 7. `prove` - a fix is a number, or it is nothing

```bash
dart run perf_doctor prove . \
  --build "flutter build apk --profile" \
  --launch "./tools/run_profile_app.sh" \
  --repeats 3 --max-fixes 3
```

The order is the point. It launches the app **unchanged** in two control groups, and the floor
is the larger of 3 x the pooled standard deviation of those launches and the drift between the
two groups. Then it applies one fix, rebuilds, measures again, and keeps the fix only if the
change is larger than that floor. Anything inside the floor is reverted and reported as "no
measurable effect" - not rounded up to a win.

```
Noise floor on the unchanged app: 4.63 ms (3 x the pooled standard deviation of 3 launches in
each of two control groups, or the drift between the groups if that is larger)
Fixes tried: 1 · improved: 0 · no measurable effect: 1

MEM001: no measurable effect
control median 1.74 -> after median 2.46 ms, delta +0.72 ms, floor 4.63 ms · 239 frames · p95 1.91 ms

Floor 4.63 ms = 3 x the pooled standard deviation of the control launches (3 x 1.54 = 4.63 ms),
from 6 launches of the unchanged app (1.76, 1.72, 1.71, 1.73, 5.51, 1.74 ms).
```

Why two groups and not one: the range inside a single set of launches is a lower bound on the
spread, not an estimate of it. Four runs that happen to agree say the app agreed four times, not
that it always agrees. One group of three once produced a 0.96 ms floor here, and the next fix
was then called "a regression" on a 1.1 ms difference that no code change could explain. The
second group makes the session-to-session drift visible (that run's controls were 1.71 to
5.51 ms), and the standard deviation replaces a range that can be near zero by luck.

The metric is the **median** frame total (build + raster) per window, with p95 printed beside
it. p95 over a few seconds of a quiet app is set by a handful of outlier frames and moves for
reasons that have nothing to do with the change under test. `--repeats` sets how many launches
each control group gets; more launches give a tighter floor, and the report prints the launches
it actually used next to the number.

`prove` runs your app and rebuilds it, so it is slow on purpose and it never touches anything
it cannot rebuild. If the build fails after a fix, the fix is reverted and the outcome is
"unmeasured" - the run does not continue on a broken tree.

### 8. `size --compare` - what grew, not two totals side by side

```bash
dart run perf_doctor size --compare old.apk:new.apk
```

```
- Before: `demo-base.apk` 53.8 MB
- After: `demo-v2.apk` 61.3 MB
- Delta: +7.5 MB

| Family | Growth |
|---|---|
| native: libapp.so (all ABIs) | +4.5 MB |
| package assets: audioplayers | +2.4 MB |
| path: assets/flutter_assets/fonts | +900.0 KB |
```

Each growth is attributed to the family that owns it - a native library across every ABI, a
dependency's asset folder, a font directory - and then to the largest single entry inside it.
"A native library grew 1.5 MB in each of three ABIs" is a different decision from "an
architecture was added", and two totals side by side cannot tell you which happened. Removed
entries are listed too, so a shrink is visible and not just a smaller number.

### 9. `patch` - the diffs `fix` will not apply

```bash
dart run perf_doctor patch .        # writes .perf_doctor/patches/*.patch
git apply .perf_doctor/patches/PERF009-orders_page-72.patch   # you decide, you apply
```

`fix` only edits what it can prove: a change it can make mechanically and re-parse. Everything
else has a shape but not a safe value - a network call that needs a timeout, a cache that needs
a bound, a listener whose removal needs a human to confirm it is not needed later. Those become
unified diffs with the reason they are only a proposal, written to `.perf_doctor/patches/`.

Nothing is applied, ever. The patches are valid `git apply` input (checked with `git apply
--check` in this repository), and each file carries the rule, the location, and the reason.

### 10. The GitHub Action - one comment, and what it did not measure

`.github/actions/perf-doctor/action.yml` (composite) plus `.github/workflows/perf-doctor.yml`.
It works on a repository with no prior setup: no baseline file, no artifacts, no secrets beyond
the default token.

```
**Static scan:** 36 finding(s) in 5 files · 5 high · 14 medium · 17 low
**Against the baseline: 2 rule(s) got worse, +2 finding(s).**
| MEM001 | 2 | 3 |
| MEM004 | 2 | 3 |

**Install size:** 51.4 MB -> 58.5 MB (+7.1 MB, +13.9%)

<sub>Not measured in this run: runtime frames, startup. A metric that did not run is reported
as not measured, never as a pass.</sub>
```

The rule that shapes the comment: **a metric that did not run is printed as "not measured",
with the reason**. No baseline file means the regression line says "not measured" and explains
how to turn it on, rather than showing a green tick it did not earn. The same for install size,
budgets and runtime numbers. One comment per pull request, updated in place on later pushes.

`perf_doctor pr-comment` builds that markdown, so you can run it locally and see exactly what
the job will post before you trust it.

### 11. `session` - one journey, one timeline

```bash
dart run perf_doctor session record --uri URI --name "home to orders" --seconds 16 --out s.json
dart run perf_doctor session analyze s.json
```

The other commands answer one question each. A session joins them, so a problem is located in
the journey: this screen, this second, this request. Recorded against the example app on Linux
desktop, which navigates from `/` to `/orders`:

```
Recorded 16s at 400ms intervals · 40 samples · 300 frames
Screens in the journey: 2 · 0 exception(s) · 1 request(s)
| Screen | Frames | Late | Median | Worst |
| / | 300 | 3 | 4.99 ms | 43.09 ms |
| /orders | 0 | - | - | - |
```

`/orders` shows 0 frames because a static screen draws nothing after its transition. That is
printed rather than hidden: a table that quietly dropped the screen would make the journey look
shorter than it was. Frames are attributed to the screen on top when the sample saw them, and
the report says so, because a transition can land on either side.

Recording costs the app a little time, and the report states the polling interval. The runtime
helper also records Flutter errors now, so a screen that throws appears in the journey instead
of disappearing.

### 12. `isolate` - what runs off the main isolate

```bash
dart run perf_doctor isolate --uri URI .
```

Two sources, kept apart: the VM says which isolates exist and what each holds, the source says
where the project spawns them and where it does heavy work inside `build`. Against a Dart VM
running one long-lived worker:

```
Running isolates: 2 (1 background, 1 main)
| main   | main       | 7.2 MB |
| worker | background | 7.2 MB |
```

`ISO001` flags work inside `build` that is not microseconds, `ISO002` flags an isolate spawned
inside a loop. Message-passing cost is not measured: the VM does not report it, and inventing a
number for it would be worse than saying so.

### 13. `symbols` - release reports that name real functions

```bash
flutter build apk --obfuscate --split-debug-info=build/symbols
dart run perf_doctor symbols --file build/symbols/app.android-arm64.symbols --stack crash.txt
```

The `.symbols` file is an ELF whose `.symtab` holds the real names. This reads that table and
maps each address in a stack to the function that owns it. Proven on a real symbol file built
here (`flutter build linux --release --obfuscate --split-debug-info`), 12,574 functions:

```
Symbol file: app.linux-x64.symbols (elf64 little-endian, 12574 functions)
Resolved: 3 of 4 address(es)
| 0x29c180 | zoneClient |
| 0xdead   | not in this file |
```

An address the file does not cover is reported as such (`SYM001`) instead of being mapped to the
nearest thing below it, which is how wrong names get attached to crashes.

### 14. `devices` - the same measurement on more than one device

```bash
dart run perf_doctor devices --files pixel4a.json,pixel8.json --labels "Pixel 4a","Pixel 8"
```

No verdict across devices: a faster phone is not a fix and a slower one is not a regression. The
report puts the rows side by side and names the metric that moves most, so "it is fine on my
device" can be checked against the other one.

### 15. `crashes` - findings inside crash stacks

```bash
dart run perf_doctor crashes --scan scan.json --crashes crash.json
```

A crash stack names a file; the scanner already flagged something in it. The match requires the
file name in a frame and, when both sides name a screen, the same screen. Each hit is labelled a
lead, not a diagnosis: the frame proves the code ran, not that this line caused the crash.

### 16. Perfetto traces in `native`

```bash
dart run perf_doctor native --file trace.json          # Perfetto/Chrome JSON trace
dart run perf_doctor native --file gfxinfo.txt         # dumpsys gfxinfo framestats
```

The JSON trace is read for frame slices: count, p50, p95, worst, late frames, and total time per
slice. A **binary** `.perfetto-trace` is detected and refused with the one command that converts
it, because reading a protobuf halfway produces numbers that look right and are not:

```
This is a binary Perfetto trace. Reading it needs the Perfetto schema, which this tool does not
carry... Convert it first: perfetto --txt -i trace.perfetto-trace -o trace.json
```

### 17. Your own rules, without a fork

```json
{
  "rules": [
    {
      "code": "TEAM001",
      "title": {"en": "print() in app code", "ar": "print() في كود التطبيق"},
      "why": {"en": "Use the team logger.", "ar": "استخدم لوجر الفريق."},
      "severity": "medium",
      "pattern": "(?<!\\.)\\bprint\\(",
      "file": "lib/.*"
    }
  ]
}
```

Drop that in `.perf_doctor/rules.json` (or pass `--rules path`) and the rules run in the same
scan, through the same suppression, baseline, SARIF and CI comment as a built-in one. A rule that
behaved differently would be a second tool inside this one.

For a rule that needs more than one line, implement `CustomRule` from
`package:perf_doctor/src/scanner/plugin_rules.dart` and pass it to
`scanProject(root, extraRules: [myRule])`. A broken pattern is skipped with the reason printed,
never silently dropped.

### 18. Device tiers for budgets

```bash
dart run perf_doctor budget check . --measure measure.json --device low
```

`flagship` (8.3 ms, 120 Hz), `mid` (16.7 ms, the default) and `low` (33.3 ms, two refresh
periods) set the frame, jank and startup thresholds. A tier only fills what the budget file does
not set: a number your team wrote down always wins. The tiers are heuristics and the report says
which one it used.

### 19. Privacy mode for network records

```bash
dart run perf_doctor network --requests req.json --privacy
```

Keeps scheme, host, method, time, size and screen. Drops the path, query, headers and body. Two
calls to the same path still group as repeats, by a hash of the path rather than the path
itself, so a report about a URL with a session token in it can be pasted into a ticket.

### 20. History inside the dashboard

```bash
dart run perf_doctor dashboard .perf_doctor/reports
```

The dashboard reads every stored report as a series: frame p95, startup, install size and heap,
first value, last value and the change, plus the rules that keep coming back build after build.
Finding counts are only compared within the same command - a size report and a scan report count
different things - and the report says a series only means something when every report comes
from the same app.

## What this does not do

- **It does not measure frames without a running build.** `scan` is static. `measure`
  needs a profile build you run; there is no "estimate" mode that pretends otherwise.
- **The runtime helper is separate and not in this package yet.** `measure` works on a
  plain Flutter profile build for frames, memory and allocations. Rebuild-per-widget and
  image-cache numbers need `ext.perf_doctor.snapshot`, which comes from a small
  debug/profile-only runtime package; without it the report says those numbers are
  unavailable instead of inventing them.
- **`prove` cannot invent a measurement environment.** It runs the commands you give it. If
  your `--launch` command cannot produce a VM service URI, it says so and claims no delta. On a
  machine with no display, a Linux desktop build needs an X server before it will draw frames.
- **`prove` has been run end to end on one platform only.** Linux desktop, a Flutter profile
  build, headless with Xvfb, in this repository. The same code path is what Android and iOS
  would use, but it has not been run there, and `doc/VERIFIED.md` says so.
- **The GitHub Action has not run on GitHub.** Every step it takes was run here as a shell
  command against this repository and produced the comment shown above; the runner wiring
  (checkout, `gh`, the token) is unexercised.
- **`patch` proposes only shapes it knows.** It covers a network call without a timeout, an
  unbounded cache, and a listener whose removal needs review. Other findings get a report line,
  not a diff, because a guessed edit is worse than no edit.
- **A binary Perfetto trace is refused, not parsed.** Export it as JSON first; the report prints
  the exact command. Reading the protobuf without its schema would produce plausible nonsense.
- **`devices` has never seen two real devices.** The layout, the spread calculation and the
  refusal to judge are proven on two runs from one machine; the cross-device claim is not.
- **`crashes` has never seen a real crash export.** The correlation rules are proven on a
  fixture with three crashes and a real scan. The input format is small on purpose so a
  Crashlytics or Sentry export can be converted with a script.
- **`symbols` reads ELF symbol tables only.** Android and Linux symbol files are ELF; an iOS
  `.symbols` file is Mach-O and is not read, which the command says rather than pretending.
- **`session` attributes frames to a screen coarsely.** During a transition a frame can be
  counted on either side; the totals are exact and the split is not.
- **It does not rewrite logic.** `setState` in build, heavy work in build, unbounded
  caches and eager lists are reported with the reason and left alone.
- **It reports iOS release settings but does not edit them.** `BUILD006` names the exact
  settings (`DEPLOYMENT_POSTPROCESSING`, `STRIP_INSTALLED_PRODUCT`) and where they go. A
  `project.pbxproj` is a generated-looking structure, and rewriting it is the kind of guess
  this tool refuses; `scripts/build_release.sh` carries the iOS build command instead.
- **Rebuild attribution is joined, not native.** The runtime counts rebuilds per widget
  type; the file:line comes from Flutter's widget inspector tree, joined on the widget
  name. When the inspector is unavailable (a release build, or an app without it) the
  counts are shown with the widget name only and the report says the location was not
  resolved.
- **Image downscaling is lossy and opt-in.** `config --images` resizes anything whose
  longest side is over `--max-side` (2048 by default), keeps the original in the backup,
  and skips a file when re-encoding would make it bigger. It never runs unless you ask.
- **The crash projection is a projection.** It needs at least two visits to a screen that
  both grew, it assumes linear growth and the memory budget you pass, and it knows nothing
  about what the platform will do first (OOM killer behaviour, swap, other apps). It says
  all of that in the output.
- **The disk walk only sees what it is given.** Without `diskDirs` it measures the platform
  temp directory (the app cache on Android and iOS). Documents and support directories are
  the app's to pass in, because finding them needs `path_provider` and the tool does not add
  a plugin to the app under test.
- **Plugin internals are not inspected.** `NATIVE002` lists the channels the code opens;
  the tool does not claim to know what a plugin does on the platform side.
- **`ListView(children:)` is not converted to a builder.** Doing it mechanically means
  hoisting the child list into a field or a switch over the index, which changes where
  state lives. It is reported, not rewritten.
- **The overlay's appearance has never been seen on a device.** It is covered by widget
  tests (hidden until toggled, shows the numbers, disposes its timer), but no screenshot
  of it exists because no Flutter app can run in this environment.
- **The const rule uses a whitelist** of Flutter classes whose const constructor was
  checked against the Flutter 3.35.5 source. `Container`, `ConstrainedBox` and `AppBar`
  are deliberately absent because they are not const, and `EdgeInsets`/`BorderRadius`
  only appear as the named constructors that are. It skips anything it cannot prove, and
  the analyzer comparison after applying catches a wrong call in a resolved project.

## Output

Every report is produced twice, English and Arabic, with `file:line`, the snippet, why it
matters, and either what was changed or why it was left alone. `--json` for CI.

`--lang en|ar|both` picks one (default `both`). Arabic output contains tables, and a
terminal without bidi support reorders those columns - the text is correct, the columns
are not. In a plain terminal, use `--lang en` or `--json`; the Arabic report reads
correctly where RTL is supported.

`--lang` only chooses what the printed report shows. `--json` ignores it: every string a
person reads is an object with both languages, so a consumer never has to pick one and
never gets English inside an Arabic report.

```json
{
  "rule": "ABI001",
  "title": { "en": "The same native libraries are shipped in 3 ABIs",
             "ar": "نفس المكتبات الأصلية متكررة في 3 معماريات" },
  "atStakeBytes": 70500000,
  "savingBytes": 45500000
}
```

Machine facts - paths, byte counts, rule codes, category keys, statuses - stay plain
values. Only prose is paired.

```bash
dart run perf_doctor scan --json --fail-on high    # exit 1 if anything high is found
```

## Repository layout

```
packages/perf_doctor_runtime/   debug/profile-only in-app half (Flutter package)
example_app/                    a Flutter screen with the problems this finds
lib/, bin/, test/               the CLI, its rules and its tests
```

`example_app/` rather than `example/` on purpose: pub resolves an `example/`
directory together with the package, and a Flutter example would then make
`dart pub get` fail on any machine without the Flutter SDK. The CLI is pure Dart and
must install cleanly in CI.

## Verified

See `doc/VERIFIED.md` for what was actually run while building this: which checks ran
against which project, which numbers came from a real artifact, and what could not be
measured in the build environment.

## License

MIT.
