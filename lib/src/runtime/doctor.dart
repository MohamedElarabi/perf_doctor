import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../model/finding.dart';
import '../report/renderer.dart';
import '../util/localized.dart';
import 'session.dart';

/// Environment and compatibility check: can this package run here at all, and
/// what will be missing if it does.
///
/// Every line is a command that was actually run. A check that could not run
/// says so instead of showing a green tick.
class CheckResult {
  CheckResult(this.name, this.status, this.detail);

  final String name;

  /// ok | missing | unknown
  final String status;
  final String detail;

  Map<String, Object?> toJson() =>
      {'check': name, 'status': status, 'detail': detail};
}

Future<Report> doctorReport({String? uri}) async {
  final checks = <CheckResult>[];
  final findings = <Finding>[];

  checks.add(_run('dart', ['--version']));
  checks.add(_run('flutter', ['--version', '--machine'],
      timeout: const Duration(seconds: 20)));

  final flutterCheck = checks.firstWhere((c) => c.name == 'flutter');
  if (flutterCheck.status == 'ok') {
    try {
      final data = jsonDecode(flutterCheck.detail.split('\n').first) as Map;
      checks.add(CheckResult('flutter version', 'ok',
          'framework ${data['frameworkVersion']}, engine ${data['engineRevision']?.toString().substring(0, 8)}'));
    } catch (_) {
      checks.add(CheckResult(
          'flutter version', 'unknown', flutterCheck.detail.split('\n').first));
    }
  }

  // Android toolchain.
  final androidHome = Platform.environment['ANDROID_HOME'] ??
      Platform.environment['ANDROID_SDK_ROOT'];
  if (androidHome == null) {
    checks.add(CheckResult('Android SDK', 'missing',
        'ANDROID_HOME and ANDROID_SDK_ROOT are both unset'));
  } else if (!Directory(androidHome).existsSync()) {
    checks.add(
        CheckResult('Android SDK', 'missing', '$androidHome does not exist'));
  } else {
    checks.add(CheckResult('Android SDK', 'ok', androidHome));
  }
  checks.add(_run('java', ['-version']));

  // VM service, when one was given.
  if (uri == null) {
    checks.add(CheckResult('VM service', 'unknown',
        'no --uri given, so reachability was not tested'));
  } else {
    try {
      final session = await VmSession.connect(uri);
      final mem = await session.memoryUsage();
      await session.close();
      checks.add(CheckResult('VM service', 'ok',
          'connected, build ${session.buildMode}, heap ${mem.heap} bytes'));
    } catch (e) {
      checks.add(CheckResult('VM service', 'missing', '$e'));
    }
  }

  for (final c in checks) {
    if (c.status != 'missing') continue;
    findings.add(Finding(
      id: 'DOCTOR001',
      type: 'build',
      severity:
          c.name == 'flutter' || c.name == 'Android SDK' ? 'high' : 'medium',
      confidence: Confidence.proven,
      recommendation: Loc(
          '${c.name} is missing or unusable: ${c.detail}. Commands that need it will refuse '
              'rather than report a number they could not measure.',
          '${c.name} ناقص أو مش شغال: ${c.detail}. الأوامر اللي محتاجاه هترفض بدل ما تطبع رقم '
              'مش قادر تقيسه.'),
      evidence: {
        'title': Loc('${c.name} unavailable', '${c.name} مش متاح'),
        'detail': Loc(c.detail, c.detail),
      },
    ));
  }

  final ok = checks.where((c) => c.status == 'ok').length;
  return Report(
    command: 'doctor',
    titleEn: 'Environment check',
    titleAr: 'فحص البيئة',
    summary: [
      Loc(
          'Checks run: ${checks.length} · ok: $ok · missing: '
              '${checks.where((c) => c.status == 'missing').length} · unknown: '
              '${checks.where((c) => c.status == 'unknown').length}',
          'الفحوصات: ${checks.length} · تمام: $ok · ناقص: '
              '${checks.where((c) => c.status == 'missing').length} · مش معروف: '
              '${checks.where((c) => c.status == 'unknown').length}'),
      Loc(
          'scan, fix and config need only Dart; measure, watch, trace, memory, cpu, startup and '
              'benchmark need a running app; size needs an APK or AAB you built.',
          'scan وfix وconfig محتاجين Dart بس؛ measure وwatch وtrace وmemory وcpu وstartup '
              'وbenchmark محتاجين تطبيق شغال؛ size محتاج APK أو AAB أنت بنيته.'),
    ],
    findings: findings,
    sections: [
      ReportSection(
        titleEn: 'Checks',
        titleAr: 'الفحوصات',
        bodyEn: _checkTable(checks, arabic: false),
        bodyAr: _checkTable(checks, arabic: true),
      ),
    ],
    facts: {
      'ok': ok,
      'missing': checks.where((c) => c.status == 'missing').length,
      'unknown': checks.where((c) => c.status == 'unknown').length,
    },
  );
}

CheckResult _run(String command, List<String> args,
    {Duration timeout = const Duration(seconds: 10)}) {
  try {
    final result = Process.runSync(command, args,
        stdoutEncoding: utf8, stderrEncoding: utf8);
    final text = '${result.stdout}${result.stderr}'.trim();
    if (result.exitCode != 0) {
      return CheckResult(
          command, 'missing', 'exit ${result.exitCode}: ${_firstLine(text)}');
    }
    return CheckResult(command, 'ok', _firstLine(text));
  } on ProcessException catch (e) {
    return CheckResult(command, 'missing', 'not on PATH (${e.message})');
  } catch (e) {
    return CheckResult(command, 'unknown', '$e');
  }
}

String _firstLine(String text) {
  final line =
      text.split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
  return line.trim();
}

String _checkTable(List<CheckResult> checks, {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(
      arabic ? '| الفحص | الحالة | التفاصيل |' : '| Check | State | Detail |');
  b.writeln('|---|---|---|');
  for (final c in checks) {
    b.writeln('| ${c.name} | ${c.status} | ${c.detail.replaceAll('|', '/')} |');
  }
  return b.toString();
}

/// Aggregates whatever reports exist into one artefact: markdown, JSON and HTML,
/// in both languages.
Future<Report> aggregateReport({
  required String root,
  Map<String, Map<String, Object?>> inputs = const {},
}) async {
  final sections = <ReportSection>[];
  final findings = <Finding>[];
  final notes = <Loc>[];
  final facts = <String, Object?>{};

  for (final entry in inputs.entries) {
    final data = entry.value;
    facts[entry.key] = data['command'] ?? entry.key;
    final rawFindings =
        (data['findings'] as List? ?? const []).whereType<Map>();
    for (final f in rawFindings) {
      final m = f.cast<String, Object?>();
      final loc = (m['location'] as Map?)?.cast<String, Object?>();
      final rec = (m['recommendation'] as Map?)?.cast<String, Object?>();
      findings.add(Finding(
        id: (m['id'] ?? '?').toString(),
        type: (m['type'] ?? entry.key).toString(),
        severity: (m['severity'] ?? 'info').toString(),
        confidence: Confidence.values.firstWhere(
            (c) => c.name == m['confidence'],
            orElse: () => Confidence.likely),
        recommendation:
            Loc((rec?['en'] ?? '').toString(), (rec?['ar'] ?? '').toString()),
        location: loc == null
            ? null
            : Location(
                file: (loc['file'] ?? '').toString(),
                line: (loc['line'] as num?)?.toInt() ?? 0),
      ));
    }
    final dataSections =
        (data['sections'] as List? ?? const []).whereType<Map>();
    for (final s in dataSections) {
      final title = (s['title'] as Map?)?.cast<String, Object?>();
      final body = (s['body'] as Map?)?.cast<String, Object?>();
      if (title == null || body == null) continue;
      sections.add(ReportSection(
        titleEn: '${entry.key}: ${title['en']}',
        titleAr: '${entry.key}: ${title['ar']}',
        bodyEn: (body['en'] ?? '').toString(),
        bodyAr: (body['ar'] ?? '').toString(),
      ));
    }
  }
  if (inputs.isEmpty) {
    notes.add(const Loc(
        'No inputs were given. Pass --scan, --measure, --size, --startup or --benchmark with '
            'report JSON files.',
        'مفيش مدخلات. مرّر --scan أو --measure أو --size أو --startup أو --benchmark بملفات '
            'تقرير JSON.'));
  }

  return Report(
    command: 'report',
    titleEn: 'Combined report',
    titleAr: 'تقرير مجمّع',
    root: root,
    summary: [
      Loc('Inputs: ${inputs.keys.join(', ')}',
          'المدخلات: ${inputs.keys.join(', ')}'),
      Loc('Findings across all inputs: ${findings.length}',
          'النتائج في كل المدخلات: ${findings.length}'),
    ],
    findings: findings,
    sections: sections,
    notes: notes,
    facts: facts,
  );
}

/// One HTML page for a report, with both languages and right-to-left support.
String renderHtml(Report report) {
  final en = _markdownToHtml(renderReport(report, arabic: false));
  final ar = _markdownToHtml(renderReport(report, arabic: true));
  return '''
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>perf_doctor - ${_escape(report.titleEn)}</title>
<style>
  :root { color-scheme: light dark; }
  body { font: 15px/1.55 -apple-system, "Segoe UI", Roboto, sans-serif; margin: 0; padding: 24px; max-width: 1100px; }
  h1 { font-size: 22px; } h2 { font-size: 18px; margin-top: 32px; } h3 { font-size: 15px; margin-top: 20px; }
  table { border-collapse: collapse; width: 100%; margin: 12px 0; font-size: 14px; }
  th, td { border: 1px solid #8884; padding: 6px 8px; text-align: start; vertical-align: top; }
  code { background: #8881; padding: 1px 4px; border-radius: 3px; }
  pre { background: #8881; padding: 12px; overflow-x: auto; border-radius: 6px; }
  .lang { display: flex; gap: 12px; margin-bottom: 12px; }
  .lang button { padding: 6px 14px; border-radius: 6px; border: 1px solid #8886; background: transparent; cursor: pointer; }
  .lang button[aria-pressed=true] { background: #3b82f6; color: white; border-color: #3b82f6; }
  [dir=rtl] { text-align: right; }
</style>
</head>
<body>
<div class="lang">
  <button id="btn-en" aria-pressed="true" onclick="show('en')">English</button>
  <button id="btn-ar" aria-pressed="false" onclick="show('ar')">العربية</button>
</div>
<div id="en" dir="ltr">$en</div>
<div id="ar" dir="rtl" hidden>$ar</div>
<script>
function show(lang) {
  document.getElementById('en').hidden = lang !== 'en';
  document.getElementById('ar').hidden = lang !== 'ar';
  document.getElementById('btn-en').setAttribute('aria-pressed', lang === 'en');
  document.getElementById('btn-ar').setAttribute('aria-pressed', lang === 'ar');
}
</script>
</body>
</html>
''';
}

/// Historical trends: every report JSON in a directory, read as a series.
Report dashboardReport(String directory) {
  final dir = Directory(directory);
  final notes = <Loc>[];
  final files = dir.existsSync()
      ? dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.json'))
          .toList()
      : <File>[];
  files.sort((a, b) => a.path.compareTo(b.path));

  final rows = <List<String>>[];
  final findings = <Finding>[];
  for (final f in files) {
    try {
      final data =
          (jsonDecode(f.readAsStringSync()) as Map).cast<String, Object?>();
      final findingsCount = (data['findings'] as List?)?.length;
      final facts = data;
      rows.add([
        p.basename(f.path),
        (data['command'] ?? '-').toString(),
        (data['ruleset'] ?? '-').toString(),
        (findingsCount ?? '-').toString(),
        (facts['totalBytes'] ?? facts['p95FrameMs'] ?? '-').toString(),
      ]);
    } catch (_) {
      notes.add(Loc('${p.basename(f.path)} did not parse as report JSON.',
          '${p.basename(f.path)} ما اتحللش كـJSON تقرير.'));
    }
  }

  // Finding counts are only comparable within one command: a size report and a
  // scan report count different things, and lining them up would invent a trend.
  final byCommand = <String, List<int>>{};
  for (final row in rows) {
    final count = int.tryParse(row[3]);
    if (count == null) continue;
    (byCommand[row[1]] ??= []).add(count);
  }
  for (final entry in byCommand.entries) {
    final counts = entry.value;
    if (counts.length > 1 && counts.last > counts.first) {
      findings.add(Finding(
        id: 'TREND001',
        type: 'performance',
        severity: 'medium',
        confidence: Confidence.proven,
        recommendation: const Loc(
            'The finding count is rising across the stored reports. Compare the newest two with '
                '`perf_doctor compare` before the next release.',
            'عدد النتائج بيزيد بين التقارير المحفوظة. قارن آخر اتنين بـ`perf_doctor compare` '
                'قبل الإصدار الجاي.'),
        evidence: {
          'title': Loc('Trend is going the wrong way in ${entry.key} reports',
              'الاتجاه في الاتجاه الغلط في تقارير ${entry.key}'),
          'detail': Loc('${counts.first} -> ${counts.last} findings',
              '${counts.first} -> ${counts.last} نتيجة'),
        },
      ));
    }
  }

  final b = StringBuffer();
  b.writeln('| File | Command | Ruleset | Findings | Key metric |');
  b.writeln('|---|---|---|---|---|');
  for (final r in rows) {
    b.writeln('| `${r[0]}` | ${r[1]} | ${r[2]} | ${r[3]} | ${r[4]} |');
  }

  return Report(
    command: 'dashboard',
    titleEn: 'History',
    titleAr: 'السجل',
    root: directory,
    summary: [
      Loc('Reports read: ${rows.length}', 'التقارير المقروءة: ${rows.length}'),
      if (rows.isEmpty)
        Loc(
            'No report JSON files in this directory yet. Every command can write one with '
                '--out.',
            'مفيش ملفات JSON في المجلد ده. كل أمر يقدر يكتب واحد بـ--out.'),
    ],
    findings: findings,
    sections: [
      ReportSection(
        titleEn: 'Reports',
        titleAr: 'التقارير',
        bodyEn: rows.isEmpty ? 'Nothing stored yet.\n' : b.toString(),
        bodyAr: rows.isEmpty ? 'مفيش حاجة متخزنة.\n' : b.toString(),
      ),
    ],
    notes: notes,
    facts: {'reports': rows.length},
    showFindingTable: true,
  );
}

String _markdownToHtml(String markdown) {
  final lines = markdown.split('\n');
  final out = StringBuffer();
  var inTable = false;
  var inCode = false;
  for (final line in lines) {
    if (line.startsWith('```')) {
      inCode = !inCode;
      out.writeln(inCode ? '<pre>' : '</pre>');
      continue;
    }
    if (inCode) {
      out.writeln(_escape(line));
      continue;
    }
    if (line.startsWith('|')) {
      final cells =
          line.split('|').skip(1).take(20).map((c) => c.trim()).toList();
      if (cells.every((c) => RegExp(r'^-{2,}$').hasMatch(c))) continue;
      if (!inTable) {
        out.writeln('<table>');
        inTable = true;
        out.writeln(
            '<tr>${cells.map((c) => '<th>${_inline(c)}</th>').join()}</tr>');
        continue;
      }
      out.writeln(
          '<tr>${cells.map((c) => '<td>${_inline(c)}</td>').join()}</tr>');
      continue;
    }
    if (inTable) {
      out.writeln('</table>');
      inTable = false;
    }
    if (line.startsWith('### ')) {
      out.writeln('<h3>${_inline(line.substring(4))}</h3>');
    } else if (line.startsWith('## ')) {
      out.writeln('<h2>${_inline(line.substring(3))}</h2>');
    } else if (line.startsWith('# ')) {
      out.writeln('<h1>${_inline(line.substring(2))}</h1>');
    } else if (line.startsWith('- ')) {
      out.writeln('<li>${_inline(line.substring(2))}</li>');
    } else if (line.trim().isEmpty) {
      out.writeln();
    } else {
      out.writeln('<p>${_inline(line)}</p>');
    }
  }
  if (inTable) out.writeln('</table>');
  return out.toString();
}

String _inline(String text) {
  var s = _escape(text);
  s = s.replaceAllMapped(
      RegExp(r'`([^`]+)`'), (m) => '<code>${m.group(1)}</code>');
  s = s.replaceAllMapped(
      RegExp(r'\*\*([^*]+)\*\*'), (m) => '<strong>${m.group(1)}</strong>');
  return s;
}

String _escape(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
