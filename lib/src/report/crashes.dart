import 'dart:convert';
import 'dart:io';

import '../model/finding.dart';
import '../report/renderer.dart';
import '../util/localized.dart';

/// Ties performance findings to crash reports.
///
/// A crash is a fact with a stack; a finding is a fact with a file and a line.
/// When they meet - a controller that is never disposed on a screen that crashes
/// with a null check in that controller's callback - the combination is worth
/// more than either alone. When they do not meet, this says that too, rather
/// than implying a link.
///
/// Crash input is a JSON list this tool defines, so it can be fed from a
/// Crashlytics or Sentry export with a small script. It has never seen a real
/// crash export here; the format and the arithmetic are what is proven.
class CrashEntry {
  CrashEntry({
    required this.message,
    required this.screen,
    required this.stack,
    this.count = 1,
    this.at,
  });

  final String message;
  final String screen;
  final List<String> stack;
  final int count;
  final String? at;

  static CrashEntry fromJson(Map<String, Object?> json, int index) {
    final stack = <String>[];
    final rawStack = json['stack'] ?? json['frames'];
    if (rawStack is List) {
      for (final frame in rawStack) {
        stack.add(frame.toString());
      }
    } else if (rawStack is String) {
      stack.addAll(rawStack.split('\n').where((l) => l.trim().isNotEmpty));
    }
    return CrashEntry(
      message: json['message']?.toString() ??
          json['reason']?.toString() ??
          'crash #$index',
      screen: json['screen']?.toString() ?? '',
      stack: stack,
      count: (json['count'] as num?)?.toInt() ?? 1,
      at: json['at']?.toString(),
    );
  }
}

/// A finding that sits in a crash stack.
class Correlation {
  Correlation({
    required this.crash,
    required this.finding,
    required this.matchedFrame,
  });

  final CrashEntry crash;
  final Finding finding;

  /// The stack frame that named the finding's file.
  final String matchedFrame;
}

/// Correlates crash stacks against findings.
///
/// A match needs the finding's file name to appear in a stack frame, and the
/// finding's screen to match when both sides name one. Anything looser produces
/// a table of coincidences.
({List<Correlation> matches, List<Loc> notes}) correlate(
  List<CrashEntry> crashes,
  List<Finding> findings,
) {
  final notes = <Loc>[];
  final matches = <Correlation>[];
  if (crashes.isEmpty) {
    notes.add(const Loc(
      'No crash reports were supplied, so nothing was correlated. Pass --crashes with a JSON '
          'list of {message, screen, stack, count}.',
      'مفيش تقارير كراش اتقدمت، فمفيش حاجة اترابطت. مرّر --crashes بملف JSON فيه '
          '{message, screen, stack, count}.',
    ));
    return (matches: matches, notes: notes);
  }
  for (final crash in crashes) {
    for (final frame in crash.stack) {
      for (final finding in findings) {
        final file = finding.location?.file;
        if (file == null) continue;
        final name = file.split('/').last;
        if (!frame.contains(name)) continue;
        // A screen on both sides must agree, or the match is a different screen
        // with a file name that happens to repeat.
        if (crash.screen.isNotEmpty &&
            finding.screen != null &&
            finding.screen!.isNotEmpty &&
            crash.screen != finding.screen) {
          continue;
        }
        matches.add(
            Correlation(crash: crash, finding: finding, matchedFrame: frame));
        break;
      }
    }
  }
  if (matches.isEmpty) {
    notes.add(const Loc(
      'No finding shares a file with a crash frame. That is a result, not a failure: the crash '
          'stack points somewhere the static rules do not look.',
      'مفيش نتيجة بتشترك في ملف مع فريم من الكراش. دي نتيجة مش فشل: الـstack بيشاور على حاجة '
          'القواعد الثابتة مش بتبص عليها.',
    ));
  }
  return (matches: matches, notes: notes);
}

Report crashReport({
  required List<CrashEntry> crashes,
  required List<Correlation> matches,
  required List<Loc> notes,
}) {
  final byScreen = <String, int>{};
  for (final crash in crashes) {
    final screen = crash.screen.isEmpty ? 'unknown' : crash.screen;
    byScreen[screen] = (byScreen[screen] ?? 0) + crash.count;
  }
  final findings = <Finding>[];
  for (final match in matches) {
    findings.add(Finding(
      id: 'CRASH001',
      type: 'stability',
      severity: 'high',
      confidence: Confidence.likely,
      location: match.finding.location,
      screen: match.crash.screen.isEmpty ? null : match.crash.screen,
      recommendation: Loc(
        'A crash stack names this file, and the scanner already flagged ${match.finding.id} here. '
            'That is a lead, not a diagnosis: the frame proves the code ran, not that this line '
            'caused the crash.',
        'الـstack بيسمّي الملف ده، والماسح كان لقى ${match.finding.id} هنا. دي خيط مش تشخيص: '
            'الفريم بيثبت إن الكود اشتغل، مش إن السطر ده سبب الكراش.',
      ),
      evidence: {
        'title': Loc('Finding in a crash stack', 'نتيجة جوه stack كراش'),
        'detail': Loc(match.matchedFrame, match.matchedFrame),
      },
    ));
  }

  final top = byScreen.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));

  return Report(
    command: 'crashes',
    titleEn: 'Crashes and findings',
    titleAr: 'الكراشات والنتايج',
    summary: [
      Loc(
          'Crash reports: ${crashes.length} · total occurrences: '
              '${crashes.fold<int>(0, (s, c) => s + c.count)}',
          'تقارير الكراش: ${crashes.length} · إجمالي المرات: '
              '${crashes.fold<int>(0, (s, c) => s + c.count)}'),
      Loc('Correlated findings: ${matches.length}',
          'نتايج اترابطت: ${matches.length}'),
    ],
    findings: findings,
    notes: notes,
    sections: [
      if (top.isNotEmpty)
        ReportSection(
          titleEn: 'Crashes by screen',
          titleAr: 'الكراشات حسب الشاشة',
          bodyEn: _screenTable(top, arabic: false),
          bodyAr: _screenTable(top, arabic: true),
        ),
    ],
    facts: {
      'crashes': crashes.length,
      'occurrences': crashes.fold<int>(0, (s, c) => s + c.count),
      'correlated': matches.length,
      'byScreen': {for (final e in byScreen.entries) e.key: e.value},
    },
  );
}

String _screenTable(List<MapEntry<String, int>> top, {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(arabic ? '| الشاشة | الكراشات |' : '| Screen | Crashes |');
  b.writeln('|---|---|');
  for (final entry in top) {
    b.writeln('| ${entry.key} | ${entry.value} |');
  }
  return b.toString();
}

/// Reads a crash list from a JSON file.
List<CrashEntry> readCrashes(String path) {
  final json = jsonDecode(File(path).readAsStringSync());
  final list = json is Map ? (json['crashes'] ?? json['issues']) : json;
  if (list is! List) {
    throw FormatException(
        '$path has no crash list. Expected a JSON array, or {"crashes": [...]}.');
  }
  final out = <CrashEntry>[];
  for (var i = 0; i < list.length; i++) {
    final item = list[i];
    if (item is Map) {
      out.add(CrashEntry.fromJson(item.cast<String, Object?>(), i));
    }
  }
  return out;
}
