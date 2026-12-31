import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../model/finding.dart';
import '../report/renderer.dart';
import '../util/localized.dart';

/// Perfetto traces, read alongside the gfxinfo parser.
///
/// A `.perfetto-trace` file is a protobuf, and decoding it properly means the
/// Perfetto schema and its intern pool. What this reads instead is the same
/// trace exported as JSON (the Chrome trace format that Perfetto's UI imports
/// and exports, and what `trace_processor`'s JSON export produces). That is a
/// real trace, not a summary: every frame slice keeps its timestamp and
/// duration.
///
/// A binary trace is detected and named as such rather than parsed wrongly,
/// with the one command that turns it into something readable.
class PerfettoResult {
  PerfettoResult({
    required this.path,
    required this.format,
    required this.frames,
    required this.slices,
    required this.notes,
  });

  final String path;

  /// `json-trace`, or `protobuf` when the file is binary.
  final String format;

  /// Frame durations in ms, in trace order.
  final List<double> frames;

  /// Slice name -> total duration in ms.
  final Map<String, double> slices;
  final List<Loc> notes;
}

/// Reads a Perfetto/Chrome JSON trace.
PerfettoResult readPerfetto(String path) {
  final bytes = File(path).readAsBytesSync();
  final notes = <Loc>[];

  // A protobuf trace has no leading '{'. Say so plainly instead of trying.
  var firstNonSpace = 0;
  while (firstNonSpace < bytes.length &&
      (bytes[firstNonSpace] == 0x20 || bytes[firstNonSpace] == 0x0a)) {
    firstNonSpace++;
  }
  if (firstNonSpace >= bytes.length || bytes[firstNonSpace] != 0x7b) {
    return PerfettoResult(
      path: path,
      format: 'protobuf',
      frames: const [],
      slices: const {},
      notes: [
        const Loc(
          'This is a binary Perfetto trace. Reading it needs the Perfetto schema, which this '
              'tool does not carry; parsing it halfway would produce numbers that look right and '
              'are not.',
          'دي trace من Perfetto بصيغة binary. قراءتها محتاجة schema بتاع Perfetto، والأداة دي '
              'مش شايلاه؛ قراءة نصها هتطلع أرقام شكلها صح ومش صح.',
        ),
        Loc(
          'Convert it first: perfetto --txt -i $path -o trace.json  (or export JSON from '
              'ui.perfetto.dev), then pass the JSON here.',
          'حوّلها الأول: perfetto --txt -i $path -o trace.json (أو صدّر JSON من '
              'ui.perfetto.dev)، وبعدين مرّر الـJSON هنا.',
        ),
      ],
    );
  }

  final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
  final events = decoded is Map
      ? (decoded['traceEvents'] as List? ?? const [])
      : (decoded is List ? decoded : const []);
  final frames = <double>[];
  final slices = <String, double>{};
  for (final event in events.whereType<Map>()) {
    final name = event['name']?.toString() ?? '';
    final dur = (event['dur'] as num?)?.toDouble();
    if (dur == null) continue;
    slices[name] = (slices[name] ?? 0) + dur / 1000.0;
    // Flutter's engine emits a slice per frame. Both the timeline marker names
    // and the app's own frames are accepted; whichever is present is counted.
    if (name == 'Frame' ||
        name == 'FRAME' ||
        name.startsWith('Frame #') ||
        name == 'Animator::BeginFrame') {
      frames.add(dur / 1000.0);
    }
  }
  if (frames.isEmpty) {
    notes.add(const Loc(
      'The trace has slices but none named like a Flutter frame. It may be an app trace without '
          'frame slices, or a system trace; this parser only reads frame slices.',
      'الـtrace فيه شرائح بس مفيش واحدة اسمها فريم Flutter. ممكن trace تطبيق من غير شرائح '
          'فريمات، أو system trace؛ المحلل ده بيقرا شرائح الفريمات بس.',
    ));
  }
  return PerfettoResult(
    path: path,
    format: 'json-trace',
    frames: frames,
    slices: slices,
    notes: notes,
  );
}

/// The report for a Perfetto trace, in the same shape the gfxinfo parser uses.
Report perfettoReport(PerfettoResult result, {int refreshHz = 60}) {
  final budget = 1000 / refreshHz;
  final sorted = [...result.frames]..sort();
  double pct(double p) {
    if (sorted.isEmpty) return 0;
    final index = ((sorted.length - 1) * p).round().clamp(0, sorted.length - 1);
    return sorted[index];
  }

  final late = result.frames.where((ms) => ms > budget).toList();
  final findings = <Finding>[];
  if (result.frames.isNotEmpty) {
    findings.add(Finding(
      id: 'PERFETTO001',
      type: 'performance',
      severity: late.length > result.frames.length * 0.05 ? 'high' : 'low',
      confidence: Confidence.proven,
      recommendation: Loc(
        '${late.length} of ${result.frames.length} frames in the trace are over the '
            '${budget.toStringAsFixed(1)}ms budget. p95 is ${pct(0.95).toStringAsFixed(2)}ms, '
            'worst ${sorted.last.toStringAsFixed(2)}ms.',
        '${late.length} من ${result.frames.length} فريم في الـtrace فوق ميزانية '
            '${budget.toStringAsFixed(1)} مللي. p95 هو ${pct(0.95).toStringAsFixed(2)} مللي، '
            'وأسوأ فريم ${sorted.last.toStringAsFixed(2)} مللي.',
      ),
      evidence: {
        'title': Loc('Frames from the trace', 'فريمات من الـtrace'),
        'detail': Loc('${result.frames.length} frames, ${late.length} late',
            '${result.frames.length} فريم، ${late.length} متأخر'),
      },
    ));
  }

  final top = result.slices.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));

  return Report(
    command: 'native',
    titleEn: 'Perfetto trace',
    titleAr: 'trace من Perfetto',
    summary: [
      Loc('File: `${result.path}` (${result.format})',
          'الملف: `${result.path}` (${result.format})'),
      Loc('Frames: ${result.frames.length} · slices: ${result.slices.length}',
          'الفريمات: ${result.frames.length} · الشرائح: ${result.slices.length}'),
      if (result.frames.isNotEmpty)
        Loc(
            'p50 ${pct(0.5).toStringAsFixed(2)}ms · p95 ${pct(0.95).toStringAsFixed(2)}ms · '
                'worst ${sorted.last.toStringAsFixed(2)}ms',
            'p50 ${pct(0.5).toStringAsFixed(2)} مللي · p95 ${pct(0.95).toStringAsFixed(2)} مللي · '
                'أسوأ ${sorted.last.toStringAsFixed(2)} مللي'),
    ],
    findings: findings,
    notes: result.notes,
    sections: [
      if (top.isNotEmpty)
        ReportSection(
          titleEn: 'Slices by total time',
          titleAr: 'الشرائح بإجمالي الوقت',
          bodyEn: _sliceTable(top, arabic: false),
          bodyAr: _sliceTable(top, arabic: true),
        ),
    ],
    facts: {
      'file': result.path,
      'format': result.format,
      'frames': result.frames.length,
      'p95Ms': pct(0.95),
      'worstMs': sorted.isEmpty ? 0 : sorted.last,
      'late': late.length,
    },
  );
}

String _sliceTable(List<MapEntry<String, double>> top, {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(arabic ? '| الشريحة | إجمالي الوقت |' : '| Slice | Total time |');
  b.writeln('|---|---|');
  for (final entry in top.take(12)) {
    b.writeln('| `${entry.key}` | ${entry.value.toStringAsFixed(1)} ms |');
  }
  return b.toString();
}

/// The gfxinfo parser and this one answer the same question from different
/// captures, so the report says which one it read.
String describeCaptureKind(String path) {
  final name = path.toLowerCase();
  if (name.endsWith('.perfetto-trace') || name.endsWith('.pftrace')) {
    return 'perfetto';
  }
  if (name.contains('gfxinfo') || name.endsWith('.txt')) return 'gfxinfo';
  if (name.endsWith('.json')) return 'perfetto-json';
  return 'unknown';
}

/// Frame totals a trace implies, for the multi-device view.
double worstOf(List<double> frames) =>
    frames.isEmpty ? 0 : frames.reduce(math.max);
