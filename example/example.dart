// A runnable example of the library API, not the command line.
//
// For the command line, see the README; for a whole app that the tool can
// analyse, see ../example_app.
import 'package:perf_doctor/perf_doctor.dart';

Future<void> main(List<String> args) async {
  final root = args.isEmpty ? '.' : args.first;

  // 1. Scan the project. Static, no build and no device.
  final scan = await scanProject(root);
  print('${scan.issues.length} finding(s) in ${scan.filesScanned} file(s)');
  for (final issue in scan.issues.take(5)) {
    print(
        '  ${issue.file}:${issue.line}  ${issue.rule.code}  ${issue.rule.titleEn}');
  }

  // 2. What the fixer would change. dryRun leaves the files alone.
  final fixer = Fixer(root);
  final plan = await fixer.apply(scan, dryRun: true);
  print('${plan.changes.length} file(s) would change');

  // 3. A built artifact, if there is one to look at.
  for (final path in ['build/app/outputs/flutter-apk/app-release.apk']) {
    try {
      final size = analyzeArtifact(path);
      print('${size.path}: ${humanBytes(size.totalBytes)}');
      for (final cause in size.causes.take(3)) {
        print('  ${cause.titleEn}');
      }
    } on Object {
      // No artifact here is normal: this example runs on any checkout.
      print('No APK at $path, skipping the size analysis.');
    }
  }
}
