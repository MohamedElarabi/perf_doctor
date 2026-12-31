import 'dart:convert';
import 'dart:io';

import 'package:perf_doctor/perf_doctor.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _source = '''
import 'package:flutter/material.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final TextEditingController search = TextEditingController();

  @override
  Widget build(BuildContext context) {
    return Text('hello');
  }
}
''';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('perf_doctor_hard');
    Directory(p.join(dir.path, 'lib')).createSync();
    File(p.join(dir.path, 'lib', 'home.dart')).writeAsStringSync(_source);
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('an inline ignore comment suppresses one finding and is counted',
      () async {
    final before = await scanProject(dir.path);
    expect(before.issues, isNotEmpty);

    File(p.join(dir.path, 'lib', 'home.dart')).writeAsStringSync(
        _source.replaceFirst('  final TextEditingController',
            '  // perf_doctor:ignore MEM001\n  final TextEditingController'));
    final after = await scanProject(dir.path);
    expect(after.issues.length, before.issues.length - 1);
    expect(after.suppressed.length, 1);
    expect(after.suppressed.first.rule.code, 'MEM001');

    // --include-suppressed turns the mechanism off for one run.
    final all = await scanProject(dir.path,
        options: const ScanOptions(respectSuppressions: false));
    expect(all.issues.length, before.issues.length);
  });

  test('an ignore file suppresses by rule and by path', () async {
    Directory(p.join(dir.path, '.perf_doctor')).createSync();
    File(p.join(dir.path, '.perf_doctor', 'ignore'))
        .writeAsStringSync('MEM001 lib/home.dart\n');
    final scan = await scanProject(dir.path);
    expect(scan.issues.where((i) => i.rule.code == 'MEM001'), isEmpty);
    expect(scan.suppressed, isNotEmpty);
  });

  test('every rule states how sure it is, and guesses say so', () async {
    final scan = await scanProject(dir.path);
    for (final issue in scan.issues) {
      expect(Confidence.values.contains(issue.rule.confidence), isTrue);
    }
    // A rule that reasons from a whitelist is not "proven".
    expect(ruleConfidence['PERF002'], Confidence.likely);
  });

  test('sarif carries locations and rule ids, and skips findings with none',
      () async {
    final scan = await scanProject(dir.path);
    final sarif = sarifReport(scanReport(scan));
    final runs = sarif['runs'] as List;
    final run = runs.first as Map;
    final results = run['results'] as List;
    expect(results, isNotEmpty);
    final first = results.first as Map;
    expect(first['ruleId'], isA<String>());
    expect(first['level'], isIn(['error', 'warning', 'note', 'none']));
    final loc =
        ((first['locations'] as List).first as Map)['physicalLocation'] as Map;
    expect((loc['artifactLocation'] as Map)['uri'], isA<String>());
  });

  test('undo refuses when a file changed after the fix', () async {
    final fixer = Fixer(dir.path);
    final scan = await scanProject(dir.path);
    final result = await fixer.apply(scan, dryRun: false, verify: false);
    expect(result.changes, isNotEmpty);

    // Someone edits the file after the fix: undo must not throw that away.
    final target = File(p.join(dir.path, result.changes.first.path));
    target.writeAsStringSync('${target.readAsStringSync()}\n// human edit\n');
    final undo = undoLast(dir.path);
    expect(undo.restored, isFalse);
    expect(undo.conflicts, contains(result.changes.first.path));
    expect(target.readAsStringSync(), contains('// human edit'));

    // Clean the conflict, then undo restores.
    target.writeAsStringSync(
        target.readAsStringSync().replaceAll('\n// human edit\n', ''));
    final clean = undoLast(dir.path);
    expect(clean.restored, isTrue);
  });

  test('baseline records the toolchain and the ruleset', () async {
    final scan = await scanProject(dir.path);
    final baseline = captureBaseline(scan);
    final json = baseline.toJson();
    expect(json['ruleset'], rulesetVersion);
    expect((json['toolchain'] as Map).containsKey('dart'), isTrue);
    final encoded = jsonEncode(json);
    final reread = jsonDecode(encoded) as Map;
    expect(reread['findings'], isA<List>());
  });

  test('a budget reports unknown instead of passing an unmeasured metric', () {
    const budget = Budget(p95FrameMs: 16.7);
    final checks = checkBudget(budget, measure: null);
    expect(checks.single.measured, isFalse);
    expect(checks.single.ok, isFalse);

    final measured = checkBudget(budget, measure: {
      'frames': {'count': 100, 'janky': 2, 'buildP95Ms': 12.0},
    });
    expect(measured.single.ok, isTrue);
  });

  test('json carries both languages on every finding field', () async {
    final scan = await scanProject(dir.path);
    final json = reportJson(scanReport(scan));
    final findings = (json['findings'] as List).cast<Map>();
    expect(findings, isNotEmpty);
    for (final f in findings) {
      final title = (f['title'] as Map).cast<String, String>();
      expect(title['en'], isNotEmpty);
      expect(title['ar'], isNotEmpty);
      final rec = (f['recommendation'] as Map).cast<String, String>();
      expect(rec['ar'], isNot(rec['en']));
    }
  });
}
