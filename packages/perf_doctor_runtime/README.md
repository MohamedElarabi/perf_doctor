# perf_doctor_runtime

The in-app half of [perf_doctor](../..). Debug and profile only.

It registers `ext.perf_doctor.snapshot`, `ext.perf_doctor.reset` and
`ext.perf_doctor.overlay`, which the `perf_doctor measure` CLI reads over the same channel
DevTools uses. It reports what the VM cannot: rebuild counts per widget, Flutter's image
cache state, and per-screen numbers.

```dart
import 'package:flutter/foundation.dart';
import 'package:perf_doctor_runtime/perf_doctor_runtime.dart';

void main() {
  if (kDebugMode || kProfileMode) {
    PerfDoctor.start();
  }
  runApp(const App());
}

// and, where the app is built:
MaterialApp(
  navigatorObservers: [PerfDoctor.navigatorObserver],
  builder: (context, child) => PerfDoctorOverlay(child: child ?? const SizedBox()),
  ...
)
```

## Per screen

`PerfDoctor.navigatorObserver` is a plain `NavigatorObserver`: it records which route is on
top, how long it stayed, the frames and jank while it was up, the rebuilds that happened
on it, and the process memory delta across its lifetime. The screen name is the route's
`settings.name`, or the route type when it has none.

`PerfDoctor.snapshot()` returns them under `screens`, and `perf_doctor measure` prints them
as a table, so the answer is "this screen is the problem" instead of an app average.

## Stored data

`PerfDoctor.start(diskDirs: [cacheDir, supportDir, documentsDir])` (or `PerfDoctor.measureDisk([...])`
later) walks those directories and reports bytes by category, the biggest files by name, and
the growth since the first walk. Install size and app-data size are different numbers, and
this is the second one.

No plugin is added for it: pass the directories the app already has. Without them the walk
covers `Directory.systemTemp`, which on Android and iOS is the app cache.

## The overlay

`PerfDoctorOverlay` wraps the app once and stays invisible until
`PerfDoctor.toggleOverlay()` (or the `ext.perf_doctor.overlay` extension with
`enabled=true`). It shows the current screen, frames, jank, build and raster p95, RSS,
image cache size and the rebuilds on this screen. It refreshes once a second - the timer
rebuilds only the overlay - and it is not in the widget tree at all when hidden.

```bash
flutter run --profile          # note the VM service URI
dart run perf_doctor measure --uri ws://127.0.0.1:PORT/ws --seconds 20
```

## Why it cannot ship in release

`PerfDoctor.start()` throws `StateError` when `kReleaseMode` is true. Rebuild counting is
a debug-only framework hook (`debugOnRebuildDirtyWidget`), and the extension is registered
through `dart:developer`, which is a no-op in AOT. There is nothing to strip because
nothing runs.

## Cost

Counting a rebuild is one integer increment and one map lookup keyed by the widget's
`Type`. Frame timings come from `SchedulerBinding.addTimingsCallback`, which Flutter
already collects. It does not walk the widget tree per frame and it does not add timeline
events, so it does not change the shape of what it measures. If you want to be sure, run
`measure` with `PerfDoctor.start(trackRebuilds: false)` and compare.

## What it does not do

- No file:line for a widget. The framework does not expose a public creation-location
  lookup for an arbitrary `Element`; the CLI resolves locations from the widget inspector
  tree instead.
- No overlay, no charts. That is deliberate: DevTools already wins there.

## Verified

`flutter analyze` clean and two widget tests passing on Flutter 3.35.5 / Dart 3.9.2:
rebuild counts per widget, image cache fields, and reset. See `doc/VERIFIED.md`.
