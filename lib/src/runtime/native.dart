import 'dart:io';

import '../model/finding.dart';
import '../report/renderer.dart';
import '../util/localized.dart';
import 'session.dart';

/// Native frame data, parsed from a capture the developer already has.
///
/// The tool cannot start a native profiler without a device and an SDK, so this
/// reads what those tools produce: `adb shell dumpsys gfxinfo <pkg> framestats`
/// (one CSV row per frame) or a Perfetto/Systrace CSV with a `dur` column. It
/// says which of the two it read, because they mean different things.
Report nativeReport({
  required String path,
  int refreshHz = 60,
}) {
  final notes = <Loc>[];
  final file = File(path);
  if (!file.existsSync()) {
    return Report(
      command: 'native',
      titleEn: 'Native frames',
      titleAr: 'فريمات النظام',
      summary: [Loc('$path does not exist.', '$path مش موجود.')],
      showFindingTable: false,
    );
  }
  final text = file.readAsStringSync();
  final budgetMs = frameBudgetMs(refreshHz);
  final findings = <Finding>[];
  var source = 'unknown';
  final durationsMs = <double>[];

  if (text.contains('Flags,FrameTimelineVsyncId') ||
      text.contains('IntendedVsync')) {
    source = 'dumpsys gfxinfo framestats';
    final lines = text.split('\n');
    var header = <String>[];
    for (final line in lines) {
      if (line.startsWith('Flags,') || line.startsWith('Flags,')) {
        header = line.split(',').map((c) => c.trim()).toList();
        continue;
      }
      if (header.isEmpty || !line.contains(',')) continue;
      final cells = line.split(',');
      if (cells.length < header.length) continue;
      int? idx(String name) {
        final i = header.indexOf(name);
        return i < 0 ? null : i;
      }

      final intended = idx('IntendedVsync');
      final completed = idx('FrameCompleted');
      if (intended == null || completed == null) continue;
      final startNs = int.tryParse(cells[intended].trim());
      final endNs = int.tryParse(cells[completed].trim());
      if (startNs == null || endNs == null) continue;
      final ms = (endNs - startNs) / 1000000.0;
      if (ms <= 0 || ms > 10000) continue;
      durationsMs.add(ms);
    }
  } else if (text.toLowerCase().contains('dur')) {
    source = 'systrace/perfetto CSV';
    final lines = text.split('\n');
    var header = <String>[];
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      final cells = line.split(',');
      if (header.isEmpty) {
        header = cells.map((c) => c.trim().toLowerCase()).toList();
        continue;
      }
      final durIndex = header.indexOf('dur');
      final nameIndex = header.indexOf('name');
      if (durIndex < 0 || cells.length <= durIndex) continue;
      final name =
          nameIndex >= 0 && cells.length > nameIndex ? cells[nameIndex] : '';
      if (!name.toLowerCase().contains('frame')) continue;
      final us = double.tryParse(cells[durIndex].trim());
      if (us == null) continue;
      durationsMs.add(us / 1000.0);
    }
  } else {
    notes.add(const Loc(
        'The file is neither dumpsys gfxinfo framestats nor a trace CSV with a dur column.',
        'الملف مش dumpsys gfxinfo framestats ولا CSV فيه عمود dur.'));
  }

  final over = durationsMs.where((d) => d > budgetMs).length;
  final p95 = durationsMs.isEmpty ? 0.0 : _pct(durationsMs, 0.95);
  if (durationsMs.isNotEmpty && over > 0) {
    findings.add(Finding(
      id: 'NATIVE001',
      type: 'performance',
      severity: over * 100 / durationsMs.length > 10 ? 'high' : 'medium',
      confidence: Confidence.proven,
      recommendation: Loc(
          '$over of ${durationsMs.length} native frames missed the ${budgetMs.toStringAsFixed(1)} ms '
              'budget. Pair this with `perf_doctor trace` on a Flutter build to see whether the '
              'miss is in the engine or in Dart.',
          '$over من ${durationsMs.length} فريم نظام عدّوا ميزانية ${budgetMs.toStringAsFixed(1)} '
              'مللي. اجمعه مع `perf_doctor trace` على بناء Flutter عشان تعرف الغلط في المحرك ولا في Dart.'),
      evidence: {
        'title': const Loc(
            'Native frames over budget', 'فريمات نظام عدّت الميزانية'),
        'detail': Loc('p95 ${p95.toStringAsFixed(1)} ms from $source',
            'p95 ${p95.toStringAsFixed(1)} مللي من $source'),
      },
    ));
  }

  return Report(
    command: 'native',
    titleEn: 'Native frames',
    titleAr: 'فريمات النظام',
    root: path,
    summary: [
      Loc('Source: $source', 'المصدر: $source'),
      Loc('Frames parsed: ${durationsMs.length}',
          'الفريمات المقروءة: ${durationsMs.length}'),
      Loc('Over the ${budgetMs.toStringAsFixed(1)} ms budget: $over',
          'اللي عدّت ميزانية ${budgetMs.toStringAsFixed(1)} مللي: $over'),
      if (durationsMs.isNotEmpty)
        Loc(
            'p50 ${_pct(durationsMs, 0.5).toStringAsFixed(1)} ms · '
                'p95 ${p95.toStringAsFixed(1)} ms · '
                'worst ${durationsMs.reduce((a, b) => a > b ? a : b).toStringAsFixed(1)} ms',
            'p50 ${_pct(durationsMs, 0.5).toStringAsFixed(1)} مللي · '
                'p95 ${p95.toStringAsFixed(1)} مللي · '
                'أسوأ ${durationsMs.reduce((a, b) => a > b ? a : b).toStringAsFixed(1)} مللي'),
      Loc(
          'This reads a capture; the tool cannot start a native profiler without a device and '
              'an SDK.',
          'ده بيقرأ تسجيل جاهز؛ الأداة مش بتشغّل بروفايلر النظام من غير جهاز وSDK.'),
    ],
    findings: findings,
    notes: notes,
    facts: {
      'frames': durationsMs.length,
      'overBudget': over,
      'p95Ms': p95,
      'source': source
    },
  );
}

double _pct(List<double> values, double p) {
  if (values.isEmpty) return 0;
  final sorted = [...values]..sort();
  final index = ((sorted.length - 1) * p).round().clamp(0, sorted.length - 1);
  return sorted[index];
}
