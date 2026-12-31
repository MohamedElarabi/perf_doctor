/// perf_doctor: find, fix and re-measure Flutter performance problems.
///
/// The static half lives in `scanner`, the repair half in `fixes`, and the
/// runtime half (over the Dart VM service) in `measure`.
library;

export 'src/config/build_config.dart';
export 'src/config/images.dart';
export 'src/fixes/apply.dart';
export 'src/fixes/diff.dart';
export 'src/measure/attribution.dart';
export 'src/measure/projection.dart';
export 'src/measure/vm_attach.dart';
export 'src/model/finding.dart';
export 'src/model/issue.dart';
export 'src/model/rules.dart';
export 'src/report/baseline.dart';
export 'src/report/budget.dart';
export 'src/report/compare.dart';
export 'src/report/renderer.dart';
export 'src/report/report.dart';
export 'src/images/analyzer.dart';
export 'src/runtime/doctor.dart';
export 'src/runtime/live.dart';
export 'src/runtime/native.dart';
export 'src/runtime/session.dart';
export 'src/runtime/startup.dart';
export 'src/scanner/scanner.dart';
export 'src/scanner/suppressions.dart';
export 'src/size/artifact.dart';
export 'src/util/localized.dart';
export 'src/util/units.dart';
