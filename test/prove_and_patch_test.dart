import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:perf_doctor/src/fixes/patches.dart';
import 'package:perf_doctor/src/model/finding.dart';
import 'package:perf_doctor/src/report/pr_comment.dart';
import 'package:perf_doctor/src/scanner/scanner.dart';
import 'package:test/test.dart';

void main() {
  group('patch proposals', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('pd_patch_');
      File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync(
          'name: demo\nenvironment:\n  sdk: ">=3.0.0 <4.0.0"\ndependencies:\n  flutter:\n    sdk: flutter\n');
      Directory(p.join(root.path, 'lib')).createSync();
    });

    tearDown(() => root.deleteSync(recursive: true));

    test('a network call with no timeout becomes an applicable diff', () async {
      File(p.join(root.path, 'lib', 'api.dart')).writeAsStringSync('''
import 'package:http/http.dart' as http;

Future<void> fetch() async {
  final response = await http.get(Uri.parse('https://example.com/orders'));
  print(response.statusCode);
}
''');
      final scan = await scanProject(root.path);
      final proposals = buildPatches(scan, root.path);
      final network = proposals.where((x) => x.rule == 'PERF009').toList();
      expect(network, isNotEmpty, reason: 'PERF009 should have a proposal');
      final diff = network.first.diff;
      expect(diff, contains('-  final response = await http.get('));
      expect(diff, contains('timeout: const Duration(seconds: 10)'));
      // Every proposal carries a reason: that is what makes it a proposal.
      expect(network.first.reason.en, contains('Proposal only'));
      expect(network.first.reason.ar, isNotEmpty);
    });

    test('writing a patch never changes the source', () async {
      File(p.join(root.path, 'lib', 'api.dart')).writeAsStringSync('''
import 'package:http/http.dart' as http;

Future<void> fetch() async {
  await http.get(Uri.parse('https://example.com/x'));
}
''');
      final before =
          File(p.join(root.path, 'lib', 'api.dart')).readAsStringSync();
      final scan = await scanProject(root.path);
      final written = writePatches(buildPatches(scan, root.path), root.path);
      final after =
          File(p.join(root.path, 'lib', 'api.dart')).readAsStringSync();
      expect(after, before);
      for (final path in written) {
        final text = File(path).readAsStringSync();
        expect(text, startsWith('# perf_doctor proposal, not applied'));
        expect(text, endsWith('\n'),
            reason: 'git apply rejects a diff with no final newline');
        expect(text, contains('@@ -'));
      }
    });
  });

  group('pr comment', () {
    test('says a metric was not measured instead of passing it', () {
      final comment = PrComment(root: Directory.systemTemp.path, scan: null);
      final text = comment.render();
      expect(text, contains('Static scan: not measured'));
      expect(text, contains('Install size: not measured'));
      expect(text, contains('never as a pass'));
    });

    test('counts findings by severity and names the fix command', () {
      final comment = PrComment(
        root: Directory.systemTemp.path,
        scan: {
          'filesScanned': 3,
          'findings': [
            {
              'id': 'MEM001',
              'severity': 'high',
              'autoFixable': true,
              'location': {'file': 'lib/a.dart', 'line': 4},
              'title': {
                'en': 'Controller is created but never disposed',
                'ar': 'x'
              },
            },
            {
              'id': 'PERF001',
              'severity': 'low',
              'location': {'file': 'lib/b.dart', 'line': 9},
              'title': {'en': 'setState is called inside build', 'ar': 'y'},
            },
          ],
        },
        fixCommand: 'perf_doctor fix . --apply',
      );
      final text = comment.render();
      expect(text, contains('2 finding(s) in 3 files'));
      expect(text, contains('1 high'));
      expect(text, contains('`lib/a.dart:4`'));
      expect(text, contains('perf_doctor fix . --apply'));
    });

    test('a missing baseline is not a clean result', () {
      final comment =
          PrComment(root: Directory.systemTemp.path, scan: {'findings': []});
      final text = comment.render();
      expect(text, contains('Against the baseline: not measured'));
      expect(text, contains('not compared'));
    });
  });

  group('location', () {
    test('a finding with no line prints as the name, not name:0', () {
      expect(const Location(file: 'libapp.so', line: 0).address, 'libapp.so');
      expect(
          const Location(file: 'lib/a.dart', line: 7).address, 'lib/a.dart:7');
    });
  });
}
