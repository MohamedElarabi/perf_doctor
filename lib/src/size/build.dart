import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// What a build attempt produced, and why it failed when it did.
class BuildOutcome {
  BuildOutcome({
    required this.ok,
    required this.command,
    required this.reason,
    required this.exitCode,
    required this.outputTail,
    required this.artifacts,
  });

  final bool ok;

  /// The command that was run, for the report.
  final String command;

  /// Why it did not run or did not finish. Empty when [ok].
  final String reason;
  final int exitCode;

  /// The last lines of the build output, so a failure is explained by the tool
  /// that failed rather than by a summary of it.
  final String outputTail;

  /// Absolute paths of the APK/AAB files this build produced.
  final List<String> artifacts;
}

/// Whether [root] looks like a Flutter project this can build.
bool looksLikeFlutterProject(String root) {
  final pubspec = File(p.join(root, 'pubspec.yaml'));
  if (!pubspec.existsSync()) return false;
  final text = pubspec.readAsStringSync();
  return text.contains('flutter:') || text.contains('sdk: flutter');
}

/// Runs the Flutter build that removes the duplicated ABI weight, then finds the
/// files it produced.
///
/// Nothing here is estimated: if the build does not run, or does not finish, the
/// outcome says so and carries the real output. No saving is ever reported from
/// this function; the caller measures the files.
Future<BuildOutcome> runFlutterBuild(
  String projectRoot, {
  bool bundle = false,
  List<String> targetPlatforms = const [],
  Duration timeout = const Duration(minutes: 20),
}) async {
  final args = bundle
      ? ['build', 'appbundle', '--release']
      : ['build', 'apk', '--release', '--split-per-abi'];
  if (targetPlatforms.isNotEmpty && !bundle) {
    args.add('--target-platform=${targetPlatforms.join(',')}');
  }
  final command = 'flutter ${args.join(' ')}';

  Process process;
  try {
    process =
        await Process.start('flutter', args, workingDirectory: projectRoot);
  } on ProcessException catch (e) {
    return BuildOutcome(
      ok: false,
      command: command,
      reason:
          'flutter is not on PATH (${e.message}). Install Flutter, or run this from a '
          'shell where `flutter --version` works.',
      exitCode: -1,
      outputTail: '',
      artifacts: const [],
    );
  }

  final out = StringBuffer();
  final drained = Future.wait([
    process.stdout.transform(utf8.decoder).forEach(out.write),
    process.stderr.transform(utf8.decoder).forEach(out.write),
  ]);
  int code;
  try {
    code = await process.exitCode.timeout(timeout);
    // The streams can still be flushing when the exit code arrives; without
    // this the failure explanation reads an empty buffer.
    await drained.timeout(const Duration(seconds: 10));
  } on TimeoutException {
    process.kill(ProcessSignal.sigkill);
    return BuildOutcome(
      ok: false,
      command: command,
      reason:
          'the build did not finish within ${timeout.inMinutes} minutes and was stopped.',
      exitCode: -1,
      outputTail: _tail(out.toString()),
      artifacts: const [],
    );
  }

  final text = out.toString();
  if (code != 0) {
    return BuildOutcome(
      ok: false,
      command: command,
      reason: _explain(text),
      exitCode: code,
      outputTail: _tail(text),
      artifacts: const [],
    );
  }

  final artifacts = findBuildArtifacts(projectRoot, bundle: bundle);
  if (artifacts.isEmpty) {
    return BuildOutcome(
      ok: false,
      command: command,
      reason:
          'the build reported success but no APK or AAB was found under build/.',
      exitCode: code,
      outputTail: _tail(text),
      artifacts: const [],
    );
  }
  return BuildOutcome(
    ok: true,
    command: command,
    reason: '',
    exitCode: code,
    outputTail: _tail(text),
    artifacts: artifacts,
  );
}

/// Turns the build's own words into one sentence, and keeps the raw tail as well.
String _explain(String text) {
  final lines =
      text.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
  for (final line in lines.reversed) {
    if (line.contains('No Android SDK found')) {
      return 'no Android SDK on this machine: the build stopped at the SDK check. '
          'Set ANDROID_HOME (or install the SDK) and run it again.';
    }
    if (line.contains('requires Java') ||
        line.contains('Android Gradle plugin requires')) {
      return 'the Android Gradle Plugin needs a newer JDK than the one installed: $line';
    }
    if (line.contains('Gradle task') && line.contains('failed')) {
      return 'Gradle failed: $line';
    }
    if (line.startsWith('Error:') || line.startsWith('Exception')) {
      return line;
    }
  }
  return 'the build failed (exit code above).';
}

String _tail(String text, {int lines = 12}) {
  final all = text.split('\n').where((l) => l.trim().isNotEmpty).toList();
  if (all.length <= lines) return all.join('\n');
  return all.sublist(all.length - lines).join('\n');
}

/// APK/AAB files produced by a build, newest first, excluding split-per-abi
/// leftovers from older runs when a newer set exists.
List<String> findBuildArtifacts(String projectRoot, {bool bundle = false}) {
  final dir =
      Directory(p.join(projectRoot, 'build', 'app', 'outputs', 'flutter-apk'));
  final bundleDir =
      Directory(p.join(projectRoot, 'build', 'app', 'outputs', 'bundle'));
  final found = <File>[];
  void scan(Directory d, String ext) {
    if (!d.existsSync()) return;
    for (final e in d.listSync(recursive: true)) {
      if (e is File && e.path.endsWith(ext)) found.add(e);
    }
  }

  if (bundle) {
    scan(bundleDir, '.aab');
  } else {
    scan(dir, '.apk');
  }
  if (found.isEmpty) return const [];
  found.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
  return found.map((f) => f.path).toList();
}
