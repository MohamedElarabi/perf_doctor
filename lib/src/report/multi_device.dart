import 'dart:convert';
import 'dart:io';

import '../model/finding.dart';
import '../report/renderer.dart';
import '../util/localized.dart';

/// One measurement, as one device reported it.
class DeviceRun {
  DeviceRun({
    required this.label,
    required this.source,
    this.frames,
    this.p95Ms,
    this.worstMs,
    this.jankyPercent,
    this.heapAfterBytes,
    this.startupMs,
    this.sizeBytes,
  });

  /// What the caller called this device, e.g. "Pixel 4a (2019)".
  final String label;
  final String source;
  final int? frames;
  final double? p95Ms;
  final double? worstMs;
  final double? jankyPercent;
  final int? heapAfterBytes;
  final double? startupMs;
  final int? sizeBytes;

  Map<String, Object?> toJson() => {
        'label': label,
        'source': source,
        if (frames != null) 'frames': frames,
        if (p95Ms != null) 'p95Ms': p95Ms,
        if (worstMs != null) 'worstMs': worstMs,
        if (jankyPercent != null) 'jankyPercent': jankyPercent,
        if (heapAfterBytes != null) 'heapAfterBytes': heapAfterBytes,
        if (startupMs != null) 'startupMs': startupMs,
        if (sizeBytes != null) 'sizeBytes': sizeBytes,
      };

  static DeviceRun fromJson(Map<String, Object?> json, String fallbackLabel,
      {String? label}) {
    double? d(Object? v) => v is num ? v.toDouble() : null;
    int? i(Object? v) => v is num ? v.toInt() : null;
    // measure --json nests frame facts under "frames"; older and simpler
    // reports keep them at the top. Both are read.
    final frames = (json['frames'] as Map?)?.cast<String, Object?>();
    final memory = (json['memory'] as Map?)?.cast<String, Object?>();
    final count = i(frames?['count'] ?? json['frames'] ?? json['frameCount']);
    final janky = i(frames?['janky']);
    final p95 = d(frames?['buildP95Ms'] ??
        frames?['p95Ms'] ??
        json['p95Ms'] ??
        json['frameP95Ms'] ??
        json['p95FrameMs']);
    final worst =
        d(frames?['worstMs'] ?? json['worstMs'] ?? json['worstFrameMs']);
    return DeviceRun(
      label: label ??
          json['device']?.toString() ??
          json['label']?.toString() ??
          fallbackLabel,
      source: json['source']?.toString() ?? fallbackLabel,
      frames: count,
      p95Ms: p95,
      worstMs: worst,
      jankyPercent: d(json['jankyPercent'] ?? json['jankyFramePercent']) ??
          ((count != null && count > 0 && janky != null)
              ? janky / count * 100
              : null),
      heapAfterBytes: i(memory?['heapAfter'] ?? json['heapAfterBytes']),
      startupMs: d(json['totalMs'] ?? json['startupMs']),
      sizeBytes: i(json['totalBytes']),
    );
  }
}

/// The same measurement from more than one device, side by side.
///
/// No verdict is produced across devices. A faster phone is not a fix, and a
/// slower one is not a regression: the numbers answer "does this reproduce on
/// the hardware people actually use", and that question has no single answer
/// the tool can compute. What it does do is put the rows next to each other and
/// name the metric that moves most, so a claim like "it is fine on my device"
/// can be checked against the other one.
Report multiDeviceReport(List<DeviceRun> runs, {double? frameBudgetMs}) {
  final findings = <Finding>[];
  final notes = <Loc>[
    const Loc(
      'This is a comparison, not a verdict. Two devices are different hardware; a difference '
          'between them is a fact about the hardware until a change is measured on both.',
      'دي مقارنة مش حكم. جهازين مختلفين في الهاردوير؛ الفرق بينهم حقيقة عن الهاردوير لحد ما '
          'يتم قياس تغيير على الاتنين.',
    ),
  ];
  if (runs.length < 2) {
    notes.add(const Loc(
        'One device is not a comparison. Pass at least two measurements.',
        'جهاز واحد مش مقارنة. مرّر قياسين على الأقل.'));
  }

  double? spreadOf(double? Function(DeviceRun) pick) {
    final values = [for (final r in runs) pick(r)].whereType<double>().toList();
    if (values.length < 2) return null;
    return values.reduce((a, b) => a > b ? a : b) -
        values.reduce((a, b) => a < b ? a : b);
  }

  final p95Spread = spreadOf((r) => r.p95Ms);
  if (p95Spread != null && p95Spread > 4) {
    final sorted = [...runs]
      ..sort((a, b) => (a.p95Ms ?? 0).compareTo(b.p95Ms ?? 0));
    findings.add(Finding(
      id: 'DEVICE001',
      type: 'performance',
      severity: 'medium',
      confidence: Confidence.proven,
      recommendation: Loc(
        'p95 frame time differs by ${p95Spread.toStringAsFixed(1)}ms across these devices, '
            'from ${sorted.first.label} (${sorted.first.p95Ms?.toStringAsFixed(1)}ms) to '
            '${sorted.last.label} (${sorted.last.p95Ms?.toStringAsFixed(1)}ms). A budget set from '
            'the fast one will fail on the slow one.',
        'p95 لوقت الفريم بيفرق ${p95Spread.toStringAsFixed(1)} مللي بين الأجهزة دي، من '
            '${sorted.first.label} (${sorted.first.p95Ms?.toStringAsFixed(1)} مللي) لـ'
            '${sorted.last.label} (${sorted.last.p95Ms?.toStringAsFixed(1)} مللي). ميزانية متحسبة '
            'على السريع هتفشل على البطيء.',
      ),
      evidence: {
        'title': Loc(
            'Frame time spread across devices', 'فرق وقت الفريم بين الأجهزة'),
        'detail': Loc('${p95Spread.toStringAsFixed(1)}ms',
            '${p95Spread.toStringAsFixed(1)} مللي'),
      },
    ));
  }

  return Report(
    command: 'devices',
    titleEn: 'The same measurement on ${runs.length} device(s)',
    titleAr: 'نفس القياس على ${runs.length} جهاز',
    summary: [
      Loc('Devices: ${runs.map((r) => r.label).join(', ')}',
          'الأجهزة: ${runs.map((r) => r.label).join('، ')}'),
      if (frameBudgetMs != null)
        Loc('Budget used for the late-frame column: ${frameBudgetMs.toStringAsFixed(1)}ms',
            'الميزانية المستخدمة لعمود الفريمات المتأخرة: ${frameBudgetMs.toStringAsFixed(1)} مللي'),
    ],
    findings: findings,
    notes: notes,
    sections: [
      ReportSection(
        titleEn: 'Side by side',
        titleAr: 'جنب بعض',
        bodyEn: _table(runs, arabic: false),
        bodyAr: _table(runs, arabic: true),
      ),
    ],
    facts: {
      'devices': [for (final r in runs) r.toJson()],
      if (p95Spread != null) 'p95SpreadMs': p95Spread,
    },
    showFindingTable: true,
  );
}

String _table(List<DeviceRun> runs, {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(arabic
      ? '| الجهاز | فريمات | p95 | أسوأ | متأخرة % | ذاكرة | بدء |'
      : '| Device | Frames | p95 | Worst | Late % | Heap | Startup |');
  b.writeln('|---|---|---|---|---|---|---|');
  for (final r in runs) {
    String f(double? v, String unit) =>
        v == null ? '-' : '${v.toStringAsFixed(1)}$unit';
    b.writeln('| ${r.label} | ${r.frames ?? '-'} | ${f(r.p95Ms, 'ms')} | '
        '${f(r.worstMs, 'ms')} | ${f(r.jankyPercent, '%')} | '
        '${r.heapAfterBytes == null ? '-' : '${(r.heapAfterBytes! / (1024 * 1024)).toStringAsFixed(1)} MB'} | '
        '${f(r.startupMs, 'ms')} |');
  }
  return b.toString();
}

/// Reads a list of measurement files, one per device.
List<DeviceRun> readDeviceRuns(List<String> paths,
    {List<String> labels = const []}) {
  final out = <DeviceRun>[];
  for (var index = 0; index < paths.length; index++) {
    final path = paths[index];
    final file = File(path);
    if (!file.existsSync()) continue;
    final json = jsonDecode(file.readAsStringSync());
    if (json is! Map) continue;
    out.add(DeviceRun.fromJson(
      json.cast<String, Object?>(),
      path.split(Platform.pathSeparator).last,
      label: index < labels.length && labels[index].trim().isNotEmpty
          ? labels[index].trim()
          : null,
    ));
  }
  return out;
}
