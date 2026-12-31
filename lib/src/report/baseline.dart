import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../model/finding.dart';
import '../scanner/scanner.dart';
import '../util/localized.dart';
import 'renderer.dart';
import 'report.dart';

/// A stored baseline: the findings of a known-good run, plus enough context to
/// tell whether a later run is comparable at all.
///
/// The toolchain fields exist so a comparison across a Flutter upgrade, a
/// different build mode or a changed ruleset can say "not like-for-like"
/// instead of quietly reporting a regression that is really a different tool.
class Baseline {
  Baseline({
    required this.findings,
    required this.ruleset,
    required this.capturedAt,
    this.flutterVersion,
    this.dartVersion,
    this.gitCommit,
    this.buildMode,
    this.root,
  });

  final List<Map<String, Object?>> findings;
  final String ruleset;
  final String capturedAt;
  final String? flutterVersion;
  final String? dartVersion;
  final String? gitCommit;
  final String? buildMode;
  final String? root;

  /// Identity of a finding for "is this new": rule + file + line. A fix that
  /// moves a line makes a finding look new, which is why `--new-only` is a
  /// review aid and not a gate.
  static String keyOf(Map<String, Object?> f) {
    final loc = (f['location'] as Map?)?.cast<String, Object?>();
    final file = loc?['file'] ?? '';
    final line = loc?['line'] ?? 0;
    return '${f['id']}|$file|$line';
  }

  Set<String> get keys => {
        for (final f in findings)
          if (f['location'] != null) keyOf(f)
      };

  Map<String, Object?> toJson() => {
        'tool': 'perf_doctor',
        'ruleset': ruleset,
        'capturedAt': capturedAt,
        if (root != null) 'root': root,
        'toolchain': {
          'flutter': flutterVersion,
          'dart': dartVersion,
          'gitCommit': gitCommit,
          'buildMode': buildMode,
        },
        'findings': findings,
      };

  static Baseline? read(String root) {
    final file = File(p.join(root, '.perf_doctor', 'baseline.json'));
    if (!file.existsSync()) return null;
    try {
      final data =
          (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
      final findings = (data['findings'] as List? ?? const [])
          .whereType<Map>()
          .map((m) => m.cast<String, Object?>())
          .toList();
      final toolchain =
          (data['toolchain'] as Map?)?.cast<String, Object?>() ?? const {};
      return Baseline(
        findings: findings,
        ruleset: data['ruleset'] as String? ?? 'unknown',
        capturedAt: data['capturedAt'] as String? ?? 'unknown',
        flutterVersion: toolchain['flutter'] as String?,
        dartVersion: toolchain['dart'] as String?,
        gitCommit: toolchain['gitCommit'] as String?,
        buildMode: toolchain['buildMode'] as String?,
        root: data['root'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Captures a baseline from a scan, with the toolchain it was taken on.
Baseline captureBaseline(ScanResult scan) => Baseline(
      findings: [
        for (final i in scan.issues) issueToFinding(i).toJson(),
      ],
      ruleset: rulesetVersion,
      capturedAt: DateTime.now().toIso8601String(),
      flutterVersion: flutterVersion(),
      dartVersion: Platform.version.split(' ').first,
      gitCommit: gitCommit(scan.root),
      root: scan.root,
    );

String? flutterVersion() {
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root != null) {
    final versionFile = File(p.join(root, 'version'));
    if (versionFile.existsSync()) {
      final v = versionFile.readAsStringSync().trim();
      if (v.isNotEmpty) return v;
    }
  }
  try {
    final result = Process.runSync('flutter', ['--version', '--machine'],
        runInShell: false, stdoutEncoding: utf8);
    if (result.exitCode == 0) {
      final data = jsonDecode(result.stdout as String) as Map;
      final fv = data['frameworkVersion'];
      if (fv is String) return fv;
    }
  } catch (_) {
    // No Flutter on PATH: the baseline says null rather than guessing.
  }
  return null;
}

String? gitCommit(String root) {
  try {
    final result = Process.runSync('git', ['rev-parse', 'HEAD'],
        workingDirectory: root, stdoutEncoding: utf8);
    if (result.exitCode == 0) return (result.stdout as String).trim();
  } catch (_) {
    // Not a git checkout.
  }
  return null;
}

/// What changed between a baseline and now, in the words the report uses.
class BaselineComparison {
  BaselineComparison({
    required this.isNew,
    required this.resolved,
    required this.comparable,
    required this.reasons,
  });

  final List<Finding> isNew;
  final List<Finding> resolved;

  /// False when the toolchain or ruleset differs: the numbers are not the same
  /// measurement, and the report says so.
  final bool comparable;
  final List<Loc> reasons;
}

BaselineComparison compareToBaseline(
  List<Finding> findings,
  Baseline baseline, {
  String? buildMode,
}) {
  final keys = baseline.keys;
  final nowKeys = <String>{};
  final added = <Finding>[];
  for (final f in findings) {
    if (f.location == null) continue;
    final key = Baseline.keyOf(f.toJson());
    nowKeys.add(key);
    if (!keys.contains(key)) added.add(f);
  }
  final resolved = <Finding>[];
  for (final old in baseline.findings) {
    if (old['location'] == null) continue;
    if (nowKeys.contains(Baseline.keyOf(old))) continue;
    resolved.add(Finding(
      id: old['id'] as String? ?? '?',
      type: old['type'] as String? ?? '?',
      severity: old['severity'] as String? ?? 'info',
      confidence: Confidence.values.firstWhere(
        (c) => c.name == old['confidence'],
        orElse: () => Confidence.likely,
      ),
      recommendation:
          const Loc('No longer found by the scanner.', 'مبقاش موجود في الفحص.'),
      location: Location(
        file: ((old['location'] as Map)['file'] ?? '') as String,
        line: ((old['location'] as Map)['line'] ?? 0) as int,
      ),
    ));
  }

  final reasons = <Loc>[];
  if (baseline.ruleset != rulesetVersion) {
    reasons.add(Loc(
      'The ruleset changed since this baseline (${baseline.ruleset} -> $rulesetVersion).',
      'مجموعة القواعد اتغيرت بعد البيزلاين (${baseline.ruleset} -> $rulesetVersion).',
    ));
  }
  final currentFlutter = flutterVersion();
  if (baseline.flutterVersion != null &&
      currentFlutter != null &&
      baseline.flutterVersion != currentFlutter) {
    reasons.add(Loc(
      'Flutter changed since this baseline (${baseline.flutterVersion} -> $currentFlutter).',
      'نسخة Flutter اتغيرت بعد البيزلاين (${baseline.flutterVersion} -> $currentFlutter).',
    ));
  }
  if (buildMode != null &&
      baseline.buildMode != null &&
      buildMode != baseline.buildMode) {
    reasons.add(Loc(
      'Build mode changed since this baseline (${baseline.buildMode} -> $buildMode).',
      'نوع البناء اتغير بعد البيزلاين (${baseline.buildMode} -> $buildMode).',
    ));
  }
  return BaselineComparison(
    isNew: added,
    resolved: resolved,
    comparable: reasons.isEmpty,
    reasons: reasons,
  );
}
