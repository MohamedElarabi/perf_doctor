import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../model/finding.dart';
import '../report/renderer.dart';
import '../scanner/scanner.dart';
import '../util/localized.dart';
import 'session.dart';

/// Startup cost: what happens before the first frame, and how long it took.
///
/// Cold start cannot be measured from a VM connection that begins after the app
/// is already running. So this reads the app's own timestamps when it has them
/// (a log file, or the runtime helper), and otherwise reports what the timeline
/// can prove - clearly labelled - instead of calling a warm measurement a cold
/// start.
Future<Report> startupReport({
  String? uri,
  String? logPath,
  String? projectRoot,
  int? previousMs,
}) async {
  final notes = <Loc>[];
  final findings = <Finding>[];
  Map<String, Object?>? timings;

  if (logPath != null) {
    final file = File(logPath);
    if (!file.existsSync()) {
      notes.add(Loc('$logPath does not exist.', '$logPath مش موجود.'));
    } else {
      try {
        timings = (jsonDecode(file.readAsStringSync()) as Map)
            .cast<String, Object?>();
      } catch (e) {
        notes.add(Loc('$logPath did not parse: $e', '$logPath ما اتحللش: $e'));
      }
    }
  }

  if (timings == null && uri != null) {
    final session = await VmSession.connect(uri);
    try {
      final snapshot = await session.appSnapshot();
      final startup = (snapshot?['startup'] as Map?)?.cast<String, Object?>();
      if (startup != null) {
        timings = startup;
        final origin = (startup['measuredFrom'] ?? '').toString();
        final fromLaunch = startup['processLaunchAvailable'] == true;
        notes.add(fromLaunch
            ? Loc('Measured from $origin.', 'مقاس من $origin.')
            : const Loc(
                'The platform did not expose process launch time, so the clock started inside '
                    'the app and this is not a cold start. No number is claimed for cold start.',
                'المنصة مش بتوفّر وقت تشغيل العملية، فالعدّ بدأ جوه التطبيق وده مش cold start. '
                    'مفيش رقم بنقوله للـcold start.'));
      } else {
        await session.startTimeline();
        await Future<void>.delayed(const Duration(seconds: 2));
        var frames = framesFromTimeline(await session.timeline());
        if (frames.isEmpty) {
          frames = framesFromSnapshot(await session.appSnapshot());
        }
        if (frames.isNotEmpty) {
          timings = {
            'firstFrameObservedMs': frames.first.totalMs,
            'framesObserved': frames.length,
          };
          notes.add(const Loc(
              'No startup timestamps were available, so this is the first frame the tool saw '
                  'after connecting - not time to first frame from launch.',
              'مفيش أرقام بدء متاحة، فده أول فريم شافته الأداة بعد الاتصال - مش زمن أول فريم '
                  'من لحظة التشغيل.'));
        }
      }
    } finally {
      await session.close();
    }
  }

  // What runs before the first frame, from the source.
  if (projectRoot != null) {
    final scan = await scanProject(projectRoot,
        options: const ScanOptions(only: {'PERF002', 'PERF010', 'PERF008'}));
    for (final issue in scan.issues.take(8)) {
      findings.add(Finding(
        id: issue.rule.code,
        type: 'startup',
        severity: issue.rule.severity.name,
        confidence: issue.rule.confidence,
        location:
            Location(file: issue.file, line: issue.line, column: issue.column),
        recommendation: Loc(issue.rule.fixEn, issue.rule.fixAr),
        evidence: {
          'title': Loc(issue.rule.titleEn, issue.rule.titleAr),
          'why': Loc(issue.rule.whyEn, issue.rule.whyAr),
          if (issue.detailEn != null)
            'detail': Loc(issue.detailEn!, issue.detailAr ?? issue.detailEn!),
        },
        fixAvailable: issue.fixable,
      ));
    }
    notes.add(Loc(
        'Work found in the source before the first frame is listed below: it runs on every '
            'launch, so it is startup cost even when no number was measured for it.',
        'الشغل اللي في الكود قبل أول فريم مذكور تحت: بيتنفذ في كل تشغيل، فهو تكلفة بدء حتى '
            'لو مفيش رقم مقاس ليه.'));
  }

  final fromLaunch = timings?['processLaunchAvailable'] == true;
  final ttff = fromLaunch
      ? (timings?['timeToFirstFrameMs'] as num?)?.toDouble()
      : (timings?['firstFrameObservedMs'] as num?)?.toDouble();
  final interactive = (timings?['timeToInteractiveMs'] as num?)?.toDouble();
  final cold = (timings?['coldStartMs'] as num?)?.toDouble();
  final warm = (timings?['warmStartMs'] as num?)?.toDouble();

  if (ttff != null && previousMs != null && ttff > previousMs) {
    findings.add(Finding(
      id: 'START001',
      type: 'startup',
      severity: 'medium',
      confidence: Confidence.proven,
      recommendation: const Loc(
          'Startup got slower than the previous build. Compare the two logs before shipping.',
          'البدء بقى أبطأ من البناء اللي قبله. قارن اللوجين قبل ما تنشر.'),
      evidence: {
        'title': const Loc('Startup regressed', 'البدء اتأخر'),
        'detail': Loc(
            '${ttff.toStringAsFixed(0)} ms now against ${previousMs.toStringAsFixed(0)} ms before',
            '${ttff.toStringAsFixed(0)} مللي دلوقتي مقابل ${previousMs.toStringAsFixed(0)} مللي قبل كده'),
      },
    ));
  }

  return Report(
    command: 'startup',
    titleEn: 'Startup',
    titleAr: 'البدء',
    summary: [
      if (cold != null)
        Loc('Cold start: ${cold.toStringAsFixed(0)} ms',
            'Cold start: ${cold.toStringAsFixed(0)} مللي'),
      if (warm != null)
        Loc('Warm start: ${warm.toStringAsFixed(0)} ms',
            'Warm start: ${warm.toStringAsFixed(0)} مللي'),
      if (ttff != null)
        Loc(
            'Time to first frame: ${ttff.toStringAsFixed(0)} ms '
                '(${fromLaunch ? 'from process launch' : 'from inside the app'})',
            'زمن أول فريم: ${ttff.toStringAsFixed(0)} مللي '
                '(${fromLaunch ? 'من تشغيل العملية' : 'من جوه التطبيق'})'),
      if (!fromLaunch && timings != null)
        Loc(
            'Cold start is not reported: this platform does not expose process launch time '
                'to Dart without a plugin.',
            'الـcold start مش مقاس: المنصة دي مش بتوفّر وقت تشغيل العملية لـDart من غير إضافة.'),
      if (interactive != null)
        Loc('Time to interactive: ${interactive.toStringAsFixed(0)} ms',
            'زمن التفاعل: ${interactive.toStringAsFixed(0)} مللي'),
      if (ttff == null && cold == null && warm == null)
        Loc(
            'No startup timing was measured in this run. Cold start needs timestamps taken '
                'inside the app before the tool connects; pass --log with the app\'s startup '
                'JSON, or register the runtime helper.',
            'مفيش توقيت بدء اتقاس في التشغيلة دي. الـcold start محتاج أرقام من جوه التطبيق قبل '
                'ما الأداة تتصل؛ مرّر --log بملف بدء التطبيق، أو سجّل حزمة التشغيل.'),
    ],
    findings: findings,
    notes: notes,
    facts: {
      'timeToFirstFrameMs': ttff,
      'timeToInteractiveMs': interactive,
      'coldStartMs': cold,
      'warmStartMs': warm,
    },
  );
}

/// Scripted scenarios, run repeatedly, compared across builds.
///
/// A scenario is a labelled window: the script drives the app (by hand or with a
/// driver), and the tool samples frames and memory for that window. Repeating it
/// gives a distribution instead of one number.
Future<Report> benchmarkReport(
  String uri, {
  required List<({String name, int seconds})> scenarios,
  int repeats = 3,
  int refreshHz = 60,
  String? isolateHint,
}) async {
  final session = await VmSession.connect(uri, isolateHint: isolateHint);
  final notes = [...session.notes];
  final budget = frameBudgetMs(refreshHz);
  final results = <({
    String name,
    int run,
    double p95,
    double worst,
    int janky,
    int frames,
    int heap
  })>[];
  final findings = <Finding>[];
  try {
    for (final scenario in scenarios) {
      for (var run = 1; run <= repeats; run++) {
        await session.startTimeline();
        await Future<void>.delayed(Duration(seconds: scenario.seconds));
        var frames = framesFromTimeline(await session.timeline());
        if (frames.isEmpty) {
          frames = framesFromSnapshot(await session.appSnapshot());
        }
        final totals = [for (final f in frames) f.totalMs];
        final p95 = _pct(totals, 0.95);
        final worst =
            totals.isEmpty ? 0.0 : totals.reduce((a, b) => a > b ? a : b);
        final janky = frames.where((f) => f.totalMs > budget).length;
        final heap = (await session.memoryUsage()).heap;
        results.add((
          name: scenario.name,
          run: run,
          p95: p95,
          worst: worst,
          janky: janky,
          frames: frames.length,
          heap: heap,
        ));
      }
    }
  } finally {
    await session.close();
  }

  final byScenario = <String,
      List<
          ({
            String name,
            int run,
            double p95,
            double worst,
            int janky,
            int frames,
            int heap
          })>>{};
  for (final r in results) {
    (byScenario[r.name] ??= []).add(r);
  }
  for (final entry in byScenario.entries) {
    final p95s = [for (final r in entry.value) r.p95];
    final median = _pct(p95s, 0.5);
    if (median > budget) {
      findings.add(Finding(
        id: 'BENCH001',
        type: 'performance',
        severity: median > budget * 2 ? 'high' : 'medium',
        confidence: Confidence.proven,
        recommendation: Loc(
            'Scenario "${entry.key}" has a median p95 of ${median.toStringAsFixed(1)} ms against '
                'a ${budget.toStringAsFixed(1)} ms budget. Fix this scenario before shipping it.',
            'السيناريو "${entry.key}" وسيط p95 بتاعه ${median.toStringAsFixed(1)} مللي مقابل '
                'ميزانية ${budget.toStringAsFixed(1)} مللي. صلّحه قبل النشر.'),
        evidence: {
          'title': const Loc('Scenario over budget', 'سيناريو عدّى الميزانية'),
          'detail': Loc(
              '${entry.value.length} run(s), worst frame ${entry.value.map((r) => r.worst).reduce((a, b) => a > b ? a : b).toStringAsFixed(1)} ms',
              '${entry.value.length} تشغيل، أسوأ فريم '
                  '${entry.value.map((r) => r.worst).reduce((a, b) => a > b ? a : b).toStringAsFixed(1)} مللي'),
        },
      ));
    }
  }

  return Report(
    command: 'benchmark',
    titleEn: 'Benchmark',
    titleAr: 'القياس المتكرر',
    summary: [
      Loc('Scenarios: ${scenarios.length} · repeats: $repeats',
          'السيناريوهات: ${scenarios.length} · التكرار: $repeats'),
      Loc('Frame budget: ${budget.toStringAsFixed(1)} ms at ${refreshHz}Hz',
          'ميزانية الفريم: ${budget.toStringAsFixed(1)} مللي عند $refreshHz هرتز'),
      Loc('Build: ${session.buildMode}', 'البناء: ${session.buildMode}'),
      if (results.every((r) => r.frames == 0))
        Loc('No frames were drawn in any run, so this benchmark measured memory and time only.',
            'مفيش فريمات اترسمت في أي تشغيل، فالقياس ده قاس الذاكرة والوقت بس.'),
    ],
    findings: findings,
    sections: [
      ReportSection(
        titleEn: 'Runs',
        titleAr: 'التشغيلات',
        bodyEn: _benchTable(results, arabic: false),
        bodyAr: _benchTable(results, arabic: true),
      ),
    ],
    notes: notes,
    facts: {
      'repeats': repeats,
      'runs': [
        for (final r in results)
          {
            'scenario': r.name,
            'run': r.run,
            'p95Ms': r.p95,
            'worstMs': r.worst,
            'janky': r.janky,
            'frames': r.frames,
            'heapBytes': r.heap,
          }
      ],
    },
  );
}

String _benchTable(
    List<
            ({
              String name,
              int run,
              double p95,
              double worst,
              int janky,
              int frames,
              int heap
            })>
        results,
    {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(arabic
      ? '| السيناريو | التشغيل | p95 | أسوأ فريم | عدّت الميزانية | الفريمات |'
      : '| Scenario | Run | p95 | Worst frame | Over budget | Frames |');
  b.writeln('|---|---|---|---|---|---|');
  for (final r in results) {
    b.writeln('| ${r.name} | ${r.run} | ${r.p95.toStringAsFixed(1)} ms | '
        '${r.worst.toStringAsFixed(1)} ms | ${r.janky} | ${r.frames} |');
  }
  return b.toString();
}

double _pct(List<double> values, double p) {
  if (values.isEmpty) return 0;
  final sorted = [...values]..sort();
  final index = ((sorted.length - 1) * p).round().clamp(0, sorted.length - 1);
  return sorted[index];
}

/// Reads the scenario file: `{"scenarios": [{"name": "open cart", "seconds": 10}]}`.
List<({String name, int seconds})> readScenarios(
    String? path, List<Loc> notes) {
  if (path == null) return [(name: 'default', seconds: 10)];
  final file = File(p.absolute(path));
  if (!file.existsSync()) {
    notes.add(Loc('$path does not exist.', '$path مش موجود.'));
    return const [];
  }
  try {
    final data =
        (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
    final list = (data['scenarios'] as List? ?? const []).whereType<Map>();
    return [
      for (final s in list)
        (
          name: (s['name'] ?? 'scenario').toString(),
          seconds: (s['seconds'] as num?)?.toInt() ?? 10
        )
    ];
  } catch (e) {
    notes.add(Loc('$path did not parse: $e', '$path ما اتحللش: $e'));
    return const [];
  }
}
