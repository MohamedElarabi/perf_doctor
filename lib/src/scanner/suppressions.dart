import 'dart:io';

import 'package:path/path.dart' as p;

import '../model/issue.dart';

/// Suppressions, from two places:
///
/// 1. An inline comment in the source: `// perf_doctor:ignore MEM001` on the
///    same line as the finding, the line above it, or anywhere in the file
///    (`// perf_doctor:ignore-file MEM001`). Several codes can be listed.
/// 2. A file at `.perf_doctor/ignore`, one rule per line:
///      MEM003                 every MEM003 anywhere
///      MEM003 lib/legacy/     MEM003 under that path
///      PERF002 lib/a.dart     PERF002 in that file
///
/// Suppressed findings are counted and reported, never silently dropped: a
/// suppression that hides a real problem is a decision someone made, and the
/// report says how many decisions are in force.
class Suppressions {
  const Suppressions(this.fileRules, this.fileWide);

  const Suppressions.empty()
      : fileRules = const [],
        fileWide = const {};

  /// (code, path prefix) pairs from the ignore file.
  final List<(String, String?)> fileRules;

  /// code -> set of files with `ignore-file` for that code.
  final Map<String, Set<String>> fileWide;

  /// Returns a short description of what suppressed this issue, or null.
  String? matches(Issue issue, String root) {
    final rel = issue.file.replaceAll(r'\', '/');
    final code = issue.rule.code;

    for (final (ruleCode, prefix) in fileRules) {
      if (ruleCode != code) continue;
      if (prefix == null || rel == prefix || rel.startsWith(prefix)) {
        return prefix == null
            ? 'ignore file: $code'
            : 'ignore file: $code $prefix';
      }
    }

    final wide = fileWide[code];
    if (wide != null && wide.contains(rel)) {
      return 'inline ignore-file comment in $rel';
    }

    // Inline, per occurrence. The comment is read from the issue's own file.
    final file = File(p.join(root, rel));
    if (!file.existsSync()) return null;
    final lines = file.readAsLinesSync();
    if (lines.isEmpty) return null;
    final from = (issue.line - 2).clamp(0, lines.length - 1);
    final to = (issue.line - 1).clamp(0, lines.length - 1);
    for (var i = from; i <= to; i++) {
      if (_commentNames(lines[i], code)) {
        return 'inline comment on $rel:${i + 1}';
      }
    }
    return null;
  }

  static bool _commentNames(String line, String code) {
    final idx = line.indexOf('perf_doctor:ignore');
    if (idx < 0) return false;
    if (line.indexOf('perf_doctor:ignore-file') == idx) return false;
    final rest = line.substring(idx + 'perf_doctor:ignore'.length);
    return _codes(rest).contains(code);
  }

  static Set<String> _codes(String text) {
    final cleaned = text.replaceAll(RegExp(r'[\[\](){},]'), ' ');
    return cleaned
        .split(RegExp(r'\s+'))
        .map((s) => s.trim().toUpperCase())
        .where((s) => RegExp(r'^[A-Z]+\d{3}$').hasMatch(s))
        .toSet();
  }
}

/// Reads the ignore file and scans the project for `ignore-file` comments.
Suppressions loadSuppressions(String root) {
  final rules = <(String, String?)>[];
  final wide = <String, Set<String>>{};

  final ignoreFile = File(p.join(root, '.perf_doctor', 'ignore'));
  if (ignoreFile.existsSync()) {
    for (final raw in ignoreFile.readAsLinesSync()) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final parts = line.split(RegExp(r'\s+'));
      final code = parts.first.toUpperCase();
      if (!RegExp(r'^[A-Z]+\d{3}$').hasMatch(code)) continue;
      final prefix = parts.length > 1 ? parts[1].replaceAll(r'\', '/') : null;
      rules.add((code, prefix));
    }
  }

  // ignore-file comments: the scanner already has the sources; a cheap pass over
  // the same tree keeps this independent of the analyzer.
  for (final dir in ['lib', 'test', 'integration_test']) {
    final d = Directory(p.join(root, dir));
    if (!d.existsSync()) continue;
    for (final e in d.listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      String text;
      try {
        text = e.readAsStringSync();
      } catch (_) {
        continue;
      }
      final idx = text.indexOf('perf_doctor:ignore-file');
      if (idx < 0) continue;
      final end = text.indexOf('\n', idx);
      final codes =
          Suppressions._codes(text.substring(idx, end < 0 ? text.length : end));
      if (codes.isEmpty) continue;
      final rel = p.relative(e.path, from: root).replaceAll(r'\', '/');
      for (final c in codes) {
        (wide[c] ??= <String>{}).add(rel);
      }
    }
  }

  return Suppressions(rules, wide);
}
