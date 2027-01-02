## 0.1.3

Two fixes, no new commands.

- `--version` printed `0.1.0` on every release, because the string in
  `bin/perf_doctor.dart` was never bumped along with the pubspec. It prints
  `0.1.3`.
- Build-mode detection asked the VM for a flag named `enable-asserts`, but the
  VM service reports it as `enable_asserts`, so the lookup never matched and
  every report said profile or release even when the app was a debug build with
  asserts on. The name is now normalised before comparing, so either spelling
  matches, and a real VM was asked to confirm it returns `enable_asserts`.
- `src/util/vm_flags.dart` holds that lookup, with a test for both spellings.

`analyzer` stays at `>=7.0.0 <9.0.0`, so the package still resolves on Dart 3.7.

## 0.1.2

The README now matches the published package; nothing else changed.

## 0.1.1

Packaging release: the code is the same as 0.1.0, the package as it arrives from pub is better.

- `example/example.dart`: a runnable example of the library API (scan, dry-run fix plan, artifact
  size). pana's "Package has an example" check was failing without it.
- `description` shortened to fit the 60-180 character range pub.dev asks for; it was 300+.
- `dart format` across `lib`, `bin`, `test` and `example`, and the 35
  `curly_braces_in_flow_control_structures` lints fixed, so `dart analyze` reports nothing.
- `archive` 3.6 -> 4.8 and `image` 4.3 -> 4.15, and the two `!` the newer `archive` made
  redundant removed from the tests.
- `src/util/units.dart` is exported, so `humanBytes` can be used by code that reads this
  package's numbers.
- `packages/perf_doctor_runtime` gained the LICENSE and CHANGELOG it needed to be publishable.

`analyzer` stays at `>=7.0.0 <9.0.0`. Moving to analyzer 14 is a two-line API change
(`NamedExpression` -> `NamedArgument`, `ClassDeclaration.name` -> `namePart.typeName`) and it
compiles and passes the suite on Dart 3.14.5, but analyzer 14 requires Dart ^3.13, which would
stop the package installing on every Flutter stable before that. The two API generations cannot
both be satisfied from one source file, so this is a deliberate floor, not an oversight.

## 0.1.0

First release.

- `scan`: static analysis for memory, rebuild, build-time, native-surface and disk problems,
  with file:line, in Arabic and English. `--json`, `--fail-on`, `--lang`.
- `fix`: applies the mechanical fixes it can prove - dispose for controllers, focus nodes,
  timers, subscriptions and binding observers, removeListener for named callbacks, bounded
  caches, const, image decode size, MediaQuery accessors, shrinkWrap where the parent bounds
  the height, Opacity over a plain colour, and Android release settings - with a backup, a
  per-file diff, a dry run, an analyze-count check with rollback, and one-command `undo`.
- `config`: release build settings, removal of unreferenced fonts and assets, and opt-in
  image downscaling.
- `baseline` and `compare`: a stored baseline and a `--fail-on-regression` exit code for CI.
- `measure`: attaches to a running profile build over the Dart VM service and reports frames,
  jank, memory, allocation holders, per-screen numbers, a leak projection with its assumption
  stated, and what the app stores on disk.
- `size`: breaks a built APK or AAB down by what is large, and ranks the causes by what
  removing each would save - duplicated native libraries first, a big image never above them.
  Decimal units (1 MB = 1,000,000 bytes), `--out` for size.json plus both markdown reports.
- `size --fix`: rewrites oversized images in the project (PNG, JPEG, animated GIF), dry run
  unless `--write`, with a backup that `undo` restores byte for byte. The saving printed is
  measured by re-encoding each file in memory.
- `size --fix --build`: runs `flutter build apk --release --split-per-abi` (or the bundle),
  measures what came out, and prints the before/after delta. If Flutter, the Android SDK or
  the build itself is missing or fails, it reports that and measures nothing.
- `--json` carries both languages for every human-readable string as `{"en": ..., "ar": ...}`;
  machine facts stay plain values. `--lang` affects the printed report only.
- One finding schema (`id`, `type`, `severity`, `confidence`, `screen`, `location`,
  `evidence`, `possibleCause`, `recommendation`, `fixAvailable`) and one renderer for
  markdown (en/ar), JSON and SARIF 2.1.0. Every command goes through them.
- `scan --sarif`, `scan --new-only`, per-rule confidence, inline and file suppressions.
- `undo` refuses to overwrite a file that changed after the fix, and names the conflicts.
- `config` reports unreferenced assets and keeps them; deletion needs `--force` or an
  allowlist.
- Baselines store Flutter, Dart, git commit, build mode, ruleset and time, so `compare`
  can say when a comparison is not like-for-like.
- `budget set|show|check` with per-metric thresholds; `compare --fail-on-regression` uses
  them when a budget exists.
- New commands: `report` (md/json/html, both languages), `doctor`, `images`, `watch`,
  `trace`, `memory`, `cpu`, `network`, `startup`, `benchmark`, `dashboard`, `native`.
- `size` reads iOS `.ipa` files as well as APK and AAB.
- `measure`, `cpu` and `watch` take `--deep`, which costs the app time and says so.
- `packages/perf_doctor_runtime`: debug/profile-only in-app half - service extensions, widget
  rebuild counts joined to file:line through the widget inspector, per-screen tracking through
  a NavigatorObserver, the disk walk, and a toggleable overlay. Throws if started in release.
