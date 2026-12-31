import 'dart:io';

import 'package:vm_service/vm_service.dart';

import '../model/finding.dart';
import '../report/renderer.dart';
import '../util/localized.dart';
import 'session.dart';

/// What is running off the main isolate, and what heavy work is still on it.
///
/// Two sources, kept separate on purpose: the VM tells us which isolates exist
/// and what each one holds; the source tells us where the app spawns them and
/// where it does not. Neither alone answers "is my jank caused by work that
/// should have been somewhere else".
class IsolateSnapshot {
  IsolateSnapshot({
    required this.name,
    required this.id,
    required this.kind,
    this.heapBytes,
    this.runnable = true,
  });

  final String name;
  final String id;

  /// main, background, or system.
  final String kind;
  final int? heapBytes;
  final bool runnable;

  Map<String, Object?> toJson() => {
        'name': name,
        'id': id,
        'kind': kind,
        if (heapBytes != null) 'heapBytes': heapBytes,
        'runnable': runnable,
      };
}

class IsolateSourceUse {
  IsolateSourceUse({
    required this.file,
    required this.line,
    required this.pattern,
    required this.snippet,
  });

  final String file;
  final int line;

  /// `Isolate.spawn`, `Isolate.run`, `compute(...)`, `ReceivePort`.
  final String pattern;
  final String snippet;
}

/// Reads the isolates a running VM has, with the heap each one holds.
Future<({List<IsolateSnapshot> isolates, List<Loc> notes})> readIsolates(
    String uri) async {
  final notes = <Loc>[];
  final session = await VmSession.connect(uri);
  final out = <IsolateSnapshot>[];
  try {
    final vm = await session.service.getVM();
    for (final ref in vm.isolates ?? const <IsolateRef>[]) {
      final name = ref.name ?? ref.id ?? 'unknown';
      // Flutter's own service isolates are named like "vm-service" or start
      // with "Isolate"; the app's main isolate is "main".
      final kind = name == 'main'
          ? 'main'
          : (name.startsWith('vm-service') ||
                  name.startsWith('background-isolate') && false ||
                  (ref.isSystemIsolate ?? false))
              ? 'system'
              : 'background';
      int? heap;
      try {
        final usage = await session.service.getMemoryUsage(ref.id!);
        heap = (usage.heapUsage ?? 0) + (usage.externalUsage ?? 0);
      } catch (_) {
        // Some isolates refuse the call while paused; the row is still useful.
      }
      out.add(IsolateSnapshot(
        name: name,
        id: ref.id ?? '',
        kind: kind,
        heapBytes: heap,
      ));
    }
  } finally {
    await session.close();
  }
  if (out.where((i) => i.kind == 'background').isEmpty) {
    notes.add(const Loc(
        'No background isolate is running. Every frame in this app is drawn by the main '
            'isolate, and any work on it is work the user waits for.',
        'مفيش isolate خلفي شغال. كل فريم في التطبيق ده بيترسم على الـmain isolate، وأي شغل '
            'عليه المستخدم بيستناه.'));
  }
  return (isolates: out, notes: notes);
}

/// Finds where the project spawns isolates and where it does heavy work inline.
({List<IsolateSourceUse> uses, List<IsolateSourceUse> inlineWork})
    readIsolateSource(String root) {
  final uses = <IsolateSourceUse>[];
  final inline = <IsolateSourceUse>[];
  final dir = Directory('$root/lib');
  if (!dir.existsSync()) return (uses: uses, inlineWork: inline);
  final patterns = <String, RegExp>{
    'Isolate.spawn': RegExp(r'Isolate\.spawn\w*\('),
    'Isolate.run': RegExp(r'Isolate\.run\('),
    'compute': RegExp(r'\bcompute\s*(<[^>]*>)?\s*\('),
    'ReceivePort': RegExp(r'ReceivePort\('),
    'SendPort': RegExp(r'SendPort\b'),
  };
  final heavy = RegExp(
      r'(jsonDecode|jsonDecodeUtf8|parse\s*\(|fromJson|compute\(|crypto|sha256|encrypt|decrypt|'
      r'sort\(|\.where\(|\.map\(|for\s*\(|while\s*\()');
  for (final entity in dir.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    final rel = entity.path.substring(root.length + 1);
    final lines = entity.readAsLinesSync();
    var inBuild = false;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.contains('Widget build(')) inBuild = true;
      if (inBuild && line.trim() == '}' && !line.startsWith('    ')) {
        inBuild = false;
      }
      for (final entry in patterns.entries) {
        if (entry.value.hasMatch(line)) {
          uses.add(IsolateSourceUse(
            file: rel,
            line: i + 1,
            pattern: entry.key,
            snippet: line.trim(),
          ));
        }
      }
      // Heavy synchronous work inside build is the case that shows up as jank.
      if (inBuild && heavy.hasMatch(line) && !line.trim().startsWith('//')) {
        inline.add(IsolateSourceUse(
          file: rel,
          line: i + 1,
          pattern: 'inline work in build',
          snippet: line.trim(),
        ));
      }
    }
  }
  return (uses: uses, inlineWork: inline);
}

Report isolateReport({
  required List<IsolateSnapshot> isolates,
  required List<IsolateSourceUse> uses,
  required List<IsolateSourceUse> inlineWork,
  required List<Loc> notes,
  String? root,
}) {
  final findings = <Finding>[];
  for (final use in inlineWork.take(12)) {
    findings.add(Finding(
      id: 'ISO001',
      type: 'performance',
      severity: 'medium',
      confidence: Confidence.likely,
      location: Location(file: use.file, line: use.line),
      recommendation: const Loc(
        'This runs on the main isolate while the frame is being built. If it is not '
            'microseconds of work, it belongs in a background isolate: Isolate.run for a one-off, '
            'a long-lived worker for a stream of jobs.',
        'ده بيشتغل على الـmain isolate والفريم بيتبني. لو مش شغل ميكروثانية، مكانه isolate '
            'خلفي: Isolate.run لحاجة مرة واحدة، أو worker دائم لسلسلة شغل.',
      ),
      evidence: {
        'title': Loc(
            'Work in build: ${use.pattern}', 'شغل جوه build: ${use.pattern}'),
        'detail': Loc(use.snippet, use.snippet),
      },
    ));
  }
  // A spawn inside a loop or a build method spawns one isolate per call.
  for (final use in uses) {
    if (use.pattern == 'Isolate.spawn' && use.snippet.contains('for')) {
      findings.add(Finding(
        id: 'ISO002',
        type: 'performance',
        severity: 'high',
        confidence: Confidence.likely,
        location: Location(file: use.file, line: use.line),
        recommendation: const Loc(
          'An isolate is spawned inside a loop. Each one costs a thread and a copy of what it '
              'closes over; a pool of one or two workers is almost always the right shape.',
          'بيتعمل isolate جوه loop. كل واحد بيكلف thread ونسخة من اللي بيقفله؛ العادة الصح '
              'worker أو اتنين بس.',
        ),
        evidence: {
          'title': Loc('Spawn in a loop', 'spawn جوه loop'),
          'detail': Loc(use.snippet, use.snippet),
        },
      ));
    }
  }

  final background = isolates.where((i) => i.kind == 'background').toList();
  final totalHeap = isolates.fold<int>(0, (s, i) => s + (i.heapBytes ?? 0));

  return Report(
    command: 'isolate',
    titleEn: 'Isolates',
    titleAr: 'الـisolates',
    root: root,
    summary: [
      Loc(
          'Running isolates: ${isolates.length} '
              '(${background.length} background, '
              '${isolates.where((i) => i.kind == 'main').length} main)',
          'isolates شغالة: ${isolates.length} (${background.length} خلفية، '
              '${isolates.where((i) => i.kind == 'main').length} رئيسية)'),
      if (totalHeap > 0)
        Loc('Heap across all isolates: ${(totalHeap / (1024 * 1024)).toStringAsFixed(1)} MB',
            'الذاكرة على كل الـisolates: ${(totalHeap / (1024 * 1024)).toStringAsFixed(1)} ميجا'),
      Loc(
          'Source: ${uses.length} isolate call(s) found in the project, '
              '${inlineWork.length} inline work site(s) inside build',
          'من السورس: ${uses.length} نداء isolate في المشروع، '
              '${inlineWork.length} مكان شغل جوه build'),
    ],
    findings: findings,
    notes: notes,
    sections: [
      if (isolates.isNotEmpty)
        ReportSection(
          titleEn: 'Isolates on the VM',
          titleAr: 'الـisolates على الـVM',
          bodyEn: _isolateTable(isolates, arabic: false),
          bodyAr: _isolateTable(isolates, arabic: true),
        ),
      if (uses.isNotEmpty)
        ReportSection(
          titleEn: 'Where the project uses isolates',
          titleAr: 'فين المشروع بيستخدم isolates',
          bodyEn: _useTable(uses, arabic: false),
          bodyAr: _useTable(uses, arabic: true),
        ),
    ],
    facts: {
      'isolates': [for (final i in isolates) i.toJson()],
      'uses': [
        for (final u in uses)
          {'file': u.file, 'line': u.line, 'pattern': u.pattern}
      ],
      'inlineWork': [
        for (final u in inlineWork) {'file': u.file, 'line': u.line}
      ],
    },
  );
}

String _isolateTable(List<IsolateSnapshot> isolates, {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(arabic ? '| الاسم | النوع | الذاكرة |' : '| Name | Kind | Heap |');
  b.writeln('|---|---|---|');
  for (final i in isolates) {
    final heap = i.heapBytes == null
        ? (arabic ? 'غير معروف' : 'unknown')
        : '${(i.heapBytes! / (1024 * 1024)).toStringAsFixed(1)} MB';
    b.writeln('| `${i.name}` | ${i.kind} | $heap |');
  }
  return b.toString();
}

String _useTable(List<IsolateSourceUse> uses, {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(
      arabic ? '| المكان | النوع | الكود |' : '| Where | Pattern | Code |');
  b.writeln('|---|---|---|');
  for (final u in uses.take(20)) {
    b.writeln('| `${u.file}:${u.line}` | ${u.pattern} | `${u.snippet}` |');
  }
  return b.toString();
}
