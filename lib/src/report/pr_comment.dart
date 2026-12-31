import 'dart:convert';
import 'dart:io';

import 'budget.dart';
import 'compare.dart';

/// Builds the single markdown comment the CI job posts on a pull request.
///
/// The rule that shapes this file: a metric that was not measured is printed as
/// "not measured", with the reason, and never as zero or as a tick. A reviewer
/// looking at a green check needs to know whether the check ran or whether it
/// had nothing to look at.
class PrComment {
  PrComment({
    required this.root,
    this.repo,
    this.runUrl,
    this.headSha,
    this.scan,
    this.baseline,
    this.sizeCompare,
    this.measure,
    this.startup,
    this.fixCommand,
    this.notes = const [],
  });

  /// Project root; the budget file is read from `<root>/.perf_doctor/budget`.
  final String root;
  final String? repo;
  final String? runUrl;
  final String? headSha;

  /// Parsed `scan --json`.
  final Map<String, Object?>? scan;

  /// Parsed `.perf_doctor/baseline.json`, when the branch has one.
  final Map<String, Object?>? baseline;

  /// Parsed `size --compare --json`.
  final Map<String, Object?>? sizeCompare;

  /// Parsed `measure --json`.
  final Map<String, Object?>? measure;

  /// Parsed `startup --json`.
  final Map<String, Object?>? startup;

  final String? fixCommand;
  final List<String> notes;

  static Map<String, Object?>? readJson(String? path) {
    if (path == null || path.isEmpty) return null;
    final file = File(path);
    if (!file.existsSync()) return null;
    final text = file.readAsStringSync().trim();
    if (text.isEmpty) return null;
    try {
      final decoded = jsonDecode(text);
      return decoded is Map<String, Object?> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  List<Map<String, Object?>> get _findings {
    final list = scan?['findings'];
    if (list is! List) return const [];
    return [
      for (final f in list)
        if (f is Map) f.cast<String, Object?>()
    ];
  }

  String render() {
    final b = StringBuffer();
    b.writeln('## Flutter performance check');
    b.writeln();
    _scanSection(b);
    _baselineSection(b);
    _sizeSection(b);
    _budgetSection(b);
    _runtimeSection(b);
    _fixSection(b);
    _notMeasuredSection(b);
    for (final note in notes) {
      b.writeln('> $note');
    }
    final parts = <String>[
      if (repo != null && repo!.isNotEmpty) repo!,
      if (headSha != null && headSha!.isNotEmpty)
        headSha!.substring(0, headSha!.length < 7 ? headSha!.length : 7),
      if (runUrl != null && runUrl!.isNotEmpty) '[run log]($runUrl)',
    ];
    if (parts.isNotEmpty) {
      b.writeln();
      b.writeln('<sub>${parts.join(' · ')}</sub>');
    }
    return b.toString();
  }

  void _scanSection(StringBuffer b) {
    if (scan == null) {
      b.writeln(
          '**Static scan: not measured.** This run produced no scan output.');
      b.writeln();
      return;
    }
    final findings = _findings;
    final files = scan!['filesScanned'];
    final high = findings.where((f) => f['severity'] == 'high').length;
    final medium = findings.where((f) => f['severity'] == 'medium').length;
    final low = findings.where((f) => f['severity'] == 'low').length;
    final auto = findings
        .where((f) => f['autoFixable'] == true || f['fixable'] == true)
        .length;
    if (findings.isEmpty) {
      b.writeln(
          '**Static scan:** no findings in ${files ?? 'the scanned'} files.');
      b.writeln();
      return;
    }
    b.writeln(
        '**Static scan:** ${findings.length} finding(s) in ${files ?? '?'} files '
        '· $high high · $medium medium · $low low'
        '${auto > 0 ? ' · $auto can be fixed automatically' : ''}');
    b.writeln();

    final shown = [
      ...findings.where((f) => f['severity'] == 'high'),
      ...findings
    ].fold<List<Map<String, Object?>>>(<Map<String, Object?>>[], (acc, f) {
      if (acc.length >= 6) return acc;
      if (!acc.contains(f)) acc.add(f);
      return acc;
    });
    b.writeln('| Where | Rule | What |');
    b.writeln('|---|---|---|');
    for (final f in shown) {
      final loc = f['location'];
      final where = loc is Map ? '${loc['file']}:${loc['line']}' : '-';
      final title = f['title'];
      final text = title is Map
          ? title['en']
          : (f['message'] is Map ? (f['message'] as Map)['en'] : '');
      b.writeln(
          '| `$where` | ${f['id'] ?? ''} | ${_short(text?.toString() ?? '')} |');
    }
    if (findings.length > shown.length) {
      b.writeln();
      b.writeln('_${findings.length - shown.length} more in the full report._');
    }
    b.writeln();
  }

  void _baselineSection(StringBuffer b) {
    if (scan == null) {
      b.writeln(
          '**Against the baseline: not measured.** There was no scan to compare.');
      b.writeln();
      return;
    }
    if (baseline == null) {
      b.writeln('**Against the baseline: not measured.** This branch has no '
          '`.perf_doctor/baseline.json` yet. Run `perf_doctor baseline` on the main branch and '
          'commit the file to turn this on. Until then a green run means "not compared", not '
          '"no regressions".');
      b.writeln();
      return;
    }
    final delta = compareReports(baseline!, scan!);
    final rows = regressions(delta);
    if (rows.isEmpty) {
      b.writeln('**Against the baseline:** no rule got worse.');
      b.writeln();
      return;
    }
    final added = rows.fold<int>(
        0, (s, r) => s + ((r['after'] as num) - (r['before'] as num)).toInt());
    b.writeln('**Against the baseline: ${rows.length} rule(s) got worse, '
        '+$added finding(s).**');
    b.writeln();
    b.writeln('| Rule | Before | After |');
    b.writeln('|---|---|---|');
    for (final r in rows.take(10)) {
      b.writeln('| ${r['rule']} | ${r['before']} | ${r['after']} |');
    }
    b.writeln();
  }

  void _sizeSection(StringBuffer b) {
    if (sizeCompare == null) {
      b.writeln(
          '**Install size: not measured.** No two artifacts were compared. To turn this '
          'on, build the base branch and this branch and pass both to '
          '`size --compare old.apk:new.apk`.');
      b.writeln();
      return;
    }
    final delta = sizeCompare!['deltaBytes'];
    if (delta is! num) {
      b.writeln(
          '**Install size: not measured.** The comparison produced no delta.');
      b.writeln();
      return;
    }
    final before = sizeCompare!['beforeBytes'];
    final sign = delta >= 0 ? '+' : '-';
    b.writeln(
        '**Install size:** ${_bytes(before)} -> ${_bytes(sizeCompare!['afterBytes'])} '
        '($sign${_bytes(delta.abs())}, ${_percent(delta, before)})');
    final families = sizeCompare!['families'];
    if (families is List && families.isNotEmpty) {
      b.writeln();
      b.writeln('| Family | Growth |');
      b.writeln('|---|---|');
      for (final f in families.take(5)) {
        if (f is Map) b.writeln('| ${f['family']} | +${_bytes(f['bytes'])} |');
      }
    }
    b.writeln();
  }

  void _budgetSection(StringBuffer b) {
    final budget = Budget.read(root);
    if (budget == null || budget.isEmpty) {
      b.writeln(
          '**Budgets: none set.** No `.perf_doctor/budget` file, so nothing is gated. '
          '`perf_doctor budget set p95FrameMs 16` turns this on.');
      b.writeln();
      return;
    }
    final checks = checkBudget(
      budget,
      measure: measure,
      size: sizeCompare,
      startup: startup,
      baseline: baseline,
      sizeBefore: sizeCompare,
    );
    if (checks.isEmpty) {
      b.writeln('**Budgets: nothing to check** in what this run measured.');
      b.writeln();
      return;
    }
    b.writeln('| Metric | Budget | Measured | Result |');
    b.writeln('|---|---|---|---|');
    for (final c in checks) {
      final measured =
          c.measured ? '${_trim(c.actual!)} ${c.unit}' : 'not measured';
      final result =
          !c.measured ? 'unknown' : (c.ok ? 'within budget' : 'over budget');
      b.writeln(
          '| ${c.metric} | ${_trim(c.limit)} ${c.unit} | $measured | $result |');
    }
    final unknown = checks.where((c) => !c.measured).length;
    if (unknown > 0) {
      b.writeln();
      b.writeln(
          '_$unknown budget(s) had nothing to measure against in this run. '
          'Unknown is not a pass._');
    }
    b.writeln();
  }

  void _runtimeSection(StringBuffer b) {
    if (measure != null) {
      final frames = measure!['frames'] ?? measure!['frameCount'];
      final p95 = measure!['p95Ms'] ?? measure!['frameP95Ms'];
      final janky = measure!['jankyPercent'] ?? measure!['jankyFramePercent'];
      b.writeln('**Runtime:** ${frames ?? '?'} frames'
          '${p95 is num ? ' · p95 ${_trim(p95)} ms' : ''}'
          '${janky is num ? ' · janky ${_trim(janky)}%' : ''}');
      b.writeln();
    }
    if (startup != null) {
      final ms = startup!['totalMs'] ?? startup!['startupMs'];
      b.writeln(
          '**Startup:** ${ms is num ? '${_trim(ms)} ms' : 'not measured'}');
      b.writeln();
    }
  }

  void _fixSection(StringBuffer b) {
    final command = fixCommand;
    if (command == null || command.isEmpty) return;
    final auto = _findings
        .where((f) => f['autoFixable'] == true || f['fixable'] == true)
        .length;
    if (auto == 0) return;
    b.writeln('```bash');
    b.writeln(
        '# $auto of these can be fixed automatically; review the diff, then re-run');
    b.writeln(command);
    b.writeln('```');
    b.writeln();
  }

  void _notMeasuredSection(StringBuffer b) {
    final missing = <String>[
      if (scan == null) 'static scan',
      if (scan != null && baseline == null) 'baseline comparison',
      if (sizeCompare == null) 'install size',
      if (Budget.read(root) == null) 'budgets (none set)',
      if (measure == null) 'runtime frames',
      if (startup == null) 'startup',
    ];
    if (missing.isEmpty) return;
    b.writeln();
    b.writeln(
        '<sub>Not measured in this run: ${missing.join(', ')}. A metric that did not '
        'run is reported as not measured, never as a pass.</sub>');
  }

  static String _trim(num v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

  static String _bytes(Object? bytes) {
    if (bytes is! num) return '?';
    final mb = bytes / (1024 * 1024);
    if (mb.abs() >= 1) return '${mb.toStringAsFixed(1)} MB';
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  static String _percent(num delta, Object? before) {
    if (before is! num || before == 0) return '?';
    final pct = delta / before * 100;
    return '${pct >= 0 ? '+' : ''}${pct.toStringAsFixed(1)}%';
  }

  static String _short(String text) {
    final one = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (one.length <= 90) return one;
    return '${one.substring(0, 87)}...';
  }
}
