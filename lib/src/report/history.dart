import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../model/finding.dart';
import '../report/renderer.dart';
import '../util/localized.dart';

/// Trends across stored reports: which metric is drifting, and which rule keeps
/// coming back.
///
/// A dashboard of one build says "here is where you are". A history says "this
/// is the fourth build in a row that grew", which is the sentence that changes
/// a decision. Everything here comes from report JSON this tool wrote, so a
/// project that has never stored a report gets an empty history and is told so.
class MetricSeries {
  MetricSeries({required this.metric, required this.points});

  final String metric;

  /// Newest last.
  final List<({String label, double value})> points;

  double? get first => points.isEmpty ? null : points.first.value;
  double? get last => points.isEmpty ? null : points.last.value;
  double? get change => (first == null || last == null) ? null : last! - first!;

  bool get isRising => points.length > 1 && last! > first!;

  Map<String, Object?> toJson() => {
        'metric': metric,
        'points': [
          for (final point in points)
            {'label': point.label, 'value': point.value}
        ],
      };
}

class History {
  History(
      {required this.series, required this.ruleCounts, required this.builds});

  final List<MetricSeries> series;

  /// Rule code -> how many builds it appeared in, and the newest count.
  final Map<String, ({int builds, int newest})> ruleCounts;

  /// The stored reports, oldest first.
  final List<String> builds;

  /// The rules that keep coming back, worst first.
  List<MapEntry<String, ({int builds, int newest})>> get persistentRules {
    final entries = ruleCounts.entries.where((e) => e.value.builds > 1).toList()
      ..sort((a, b) => b.value.builds.compareTo(a.value.builds));
    return entries;
  }
}

/// Reads every report JSON in [directory] and folds it into a history.
History readHistory(String directory, {int limit = 20}) {
  final dir = Directory(directory);
  final files = dir.existsSync()
      ? dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.json'))
          .toList()
      : <File>[];
  // Filesystem timestamps can tie to the second; the path breaks the tie so the
  // series has a stable order rather than whatever the directory listing gave.
  files.sort((a, b) {
    final byTime = a.statSync().modified.compareTo(b.statSync().modified);
    return byTime != 0 ? byTime : a.path.compareTo(b.path);
  });
  final kept =
      files.length > limit ? files.sublist(files.length - limit) : files;

  final p95 = <({String label, double value})>[];
  final startup = <({String label, double value})>[];
  final size = <({String label, double value})>[];
  final heap = <({String label, double value})>[];
  final ruleCounts = <String, ({int builds, int newest})>{};
  final builds = <String>[];

  for (final file in kept) {
    Map<String, Object?> data;
    try {
      data =
          (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
    } catch (_) {
      continue;
    }
    final label = _label(file, data);
    builds.add(label);
    final command = data['command']?.toString() ?? '';

    void add(List<({String label, double value})> into, Object? value) {
      if (value is num) into.add((label: label, value: value.toDouble()));
    }

    // The frame metric has lived under a few names as commands were added; read
    // every one rather than losing a build from the series.
    add(p95, data['p95Ms'] ?? data['frameP95Ms'] ?? data['p95FrameMs']);
    add(startup,
        data['totalMs'] ?? data['startupMs'] ?? data['timeToFirstFrameMs']);
    add(size, data['totalBytes'] ?? data['afterBytes']);
    final memory = (data['memory'] as Map?)?.cast<String, Object?>();
    add(heap, memory?['heapAfter'] ?? data['heapAfter']);

    final findings = (data['findings'] as List? ?? const []).whereType<Map>();
    final seen = <String>{};
    for (final finding in findings) {
      final code = finding['id']?.toString();
      if (code == null) continue;
      seen.add(code);
    }
    for (final code in seen) {
      final prev = ruleCounts[code];
      ruleCounts[code] = (builds: (prev?.builds ?? 0) + 1, newest: 1);
    }
    // A rule that is gone from the newest build should not keep its count.
    if (command.isNotEmpty) {
      for (final code in ruleCounts.keys.toList()) {
        if (!seen.contains(code)) {
          final prev = ruleCounts[code]!;
          ruleCounts[code] = (builds: prev.builds, newest: 0);
        }
      }
    }
  }

  return History(
    series: [
      if (p95.isNotEmpty) MetricSeries(metric: 'frame p95 (ms)', points: p95),
      if (startup.isNotEmpty)
        MetricSeries(metric: 'startup (ms)', points: startup),
      if (size.isNotEmpty)
        MetricSeries(metric: 'install size (bytes)', points: size),
      if (heap.isNotEmpty)
        MetricSeries(metric: 'heap after (bytes)', points: heap),
    ],
    ruleCounts: ruleCounts,
    builds: builds,
  );
}

String _label(File file, Map<String, Object?> data) {
  final explicit = data['label'] ?? data['name'] ?? data['startedAt'];
  if (explicit is String && explicit.isNotEmpty) {
    return explicit.length > 19 ? explicit.substring(0, 19) : explicit;
  }
  final stamp = file.statSync().modified.toIso8601String();
  return stamp.substring(0, 19).replaceFirst('T', ' ');
}

/// The trend half of the dashboard report.
ReportSection historySection(History history, {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(arabic
      ? '_السلسلة معناها حاجة واحدة بس لو كل التقارير من نفس التطبيق. لو حطيت تقارير تطبيقات '
          'مختلفة في نفس المجلد، الفرق بينها مش اتجاه._'
      : '_A series only means something when every report comes from the same app. Reports from '
          'different apps in one directory produce a difference, not a trend._');
  b.writeln();
  if (history.builds.isEmpty) {
    b.writeln(arabic
        ? 'مفيش تقارير متخزنة، فمفيش سجل. كل أمر بيكتب JSON بـ--out، والمجلد ده بيتقرا كسلسلة.'
        : 'No stored reports, so no history. Every command writes JSON with --out, and this '
            'directory is read as a series.');
    return ReportSection(
        titleEn: 'Trends',
        titleAr: 'الاتجاهات',
        bodyEn: b.toString(),
        bodyAr: b.toString());
  }
  b.writeln(arabic
      ? '| المقياس | أول قيمة | آخر قيمة | الفرق | عدد البناآت |'
      : '| Metric | First | Last | Change | Builds |');
  b.writeln('|---|---|---|---|---|');
  for (final series in history.series) {
    final change = series.change ?? 0;
    final sign = change > 0 ? '+' : '';
    b.writeln(
        '| ${series.metric} | ${_fmt(series.first)} | ${_fmt(series.last)} | '
        '$sign${_fmt(change)} | ${series.points.length} |');
  }
  final persistent = history.persistentRules;
  if (persistent.isNotEmpty) {
    b.writeln();
    b.writeln(arabic
        ? '| القاعدة | ظهرت في | آخر بناء |'
        : '| Rule | Appeared in | In the newest build |');
    b.writeln('|---|---|---|');
    for (final entry in persistent.take(8)) {
      b.writeln('| ${entry.key} | ${entry.value.builds} builds | '
          '${entry.value.newest == 1 ? 'yes' : 'no'} |');
    }
  }
  return ReportSection(
      titleEn: 'Trends',
      titleAr: 'الاتجاهات',
      bodyEn: b.toString(),
      bodyAr: b.toString());
}

/// Findings the trend itself raises.
List<Finding> historyFindings(History history) {
  final out = <Finding>[];
  for (final series in history.series) {
    if (series.points.length < 2 || !series.isRising) continue;
    final change = series.change!;
    out.add(Finding(
      id: 'TREND002',
      type: 'performance',
      severity: 'medium',
      confidence: Confidence.proven,
      recommendation: Loc(
        '${series.metric} rose across the last ${series.points.length} stored reports '
            '(${_fmt(series.first)} -> ${_fmt(series.last)}). A single build that moved could be '
            'noise; a series that keeps moving is a decision.',
        '${series.metric} زاد على آخر ${series.points.length} تقارير مخزنة '
            '(${_fmt(series.first)} -> ${_fmt(series.last)}). بناء واحد اتحرك ممكن يكون ضوضاء؛ '
            'سلسلة بتتحرك باستمرار دي قرار.',
      ),
      evidence: {
        'title': Loc('Rising: ${series.metric}', 'بيزيد: ${series.metric}'),
        'detail': Loc('+${_fmt(change)} over ${series.points.length} builds',
            '+${_fmt(change)} على ${series.points.length} بناء'),
      },
    ));
  }
  for (final entry
      in history.persistentRules.where((e) => e.value.newest == 1).take(3)) {
    out.add(Finding(
      id: 'TREND003',
      type: 'performance',
      severity: 'low',
      confidence: Confidence.proven,
      recommendation: Loc(
        '${entry.key} has been reported in ${entry.value.builds} stored builds and is still '
            'there. Either it is not being fixed, or it is being ignored; both are worth a decision.',
        '${entry.key} ظهرت في ${entry.value.builds} بناء مخزن ولسه موجودة. يا إما مش بتتصلح، '
            'يا إما بتتجاهل؛ الاتنين محتاجين قرار.',
      ),
      evidence: {
        'title':
            Loc('Persistent rule: ${entry.key}', 'قاعدة مستمرة: ${entry.key}'),
        'detail':
            Loc('${entry.value.builds} builds', '${entry.value.builds} بناء'),
      },
    ));
  }
  return out;
}

String _fmt(double? value) {
  if (value == null) return '-';
  if (value.abs() >= 1024 * 1024) {
    return '${(value / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  if (value.abs() >= 1024) return '${(value / 1024).toStringAsFixed(0)} KB';
  return value.toStringAsFixed(2);
}

/// Where a project keeps its reports when nobody says otherwise.
String defaultReportDir(String root) => p.join(root, '.perf_doctor', 'reports');
