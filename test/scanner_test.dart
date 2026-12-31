import 'package:perf_doctor/perf_doctor.dart';
import 'package:test/test.dart';

const _leaky = '''
import 'package:flutter/material.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final TextEditingController search = TextEditingController();
  final Map<String, int> cache = {};

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    cache[DateTime.now().toString()] = width.toInt();
    if (width > 100) {
      setState(() {});
    }
    return const SizedBox();
  }
}
''';

void main() {
  test(
      'finds an undisposed controller, an unbounded cache and a setState in build',
      () {
    final issues = analyzeSource(relPath: 'lib/home.dart', source: _leaky);
    final codes = issues.map((i) => i.rule.code).toList();
    expect(codes, contains('MEM001'));
    expect(codes, contains('MEM004'));
    expect(codes, contains('PERF001'));
    expect(codes, contains('PERF004'));
  });

  test('the undisposed controller has a fix that inserts a dispose override',
      () {
    final issues = analyzeSource(relPath: 'lib/home.dart', source: _leaky);
    final leak = issues.firstWhere((i) => i.rule.code == 'MEM001');
    expect(leak.fixable, isTrue);
    final edit = leak.fix!.edits.single;
    expect(edit.replacement, contains('search.dispose();'));
    expect(edit.replacement, contains('super.dispose();'));
  });

  test('setState in build is reported and never auto-fixed', () {
    final issues = analyzeSource(relPath: 'lib/home.dart', source: _leaky);
    final setState = issues.firstWhere((i) => i.rule.code == 'PERF001');
    expect(setState.fixable, isFalse);
  });

  test('const is added only when every argument is a constant', () {
    const source = '''
Widget build(BuildContext context) {
  final label = DateTime.now().toString();
  return Column(children: [Text('fixed'), Text(label)]);
}
''';
    final issues = analyzeSource(relPath: 'lib/a.dart', source: source);
    final consts = issues.where((i) => i.rule.code == 'PERF003').toList();
    // Column is not const because one child is not; only the literal Text is.
    expect(consts.length, 1);
    expect(consts.single.snippet, contains("Text('fixed')"));
  });

  test('an image with a literal size gets a decode size', () {
    const source = '''
Widget build(BuildContext context) {
  return Image.asset('assets/logo.png', width: 48, height: 48);
}
''';
    final issues = analyzeSource(relPath: 'lib/a.dart', source: source);
    final image = issues.firstWhere((i) => i.rule.code == 'MEM003');
    expect(image.fixable, isTrue);
    expect(image.fix!.edits.single.replacement, contains('cacheWidth: 144'));
  });
}
