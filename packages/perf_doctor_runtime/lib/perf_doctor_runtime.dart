/// Debug/profile-only runtime half of perf_doctor.
///
/// Nothing here is compiled into a release build in any useful way: [PerfDoctor.start]
/// throws in release mode, and every hook it installs is a debug-only framework hook.
library;

export 'src/disk.dart';
export 'src/overlay.dart';
export 'src/perf_doctor.dart';
export 'src/screen_tracker.dart';
