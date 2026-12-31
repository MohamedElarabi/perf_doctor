import 'package:perf_doctor/perf_doctor.dart';
import 'package:test/test.dart';

const _screen = '''
import 'package:flutter/material.dart';

class OrdersPage extends StatefulWidget {
  const OrdersPage({super.key});
  @override
  State<OrdersPage> createState() => _OrdersPageState();
}

class _OrdersPageState extends State<OrdersPage> {
  final TextEditingController filter = TextEditingController();
  final Map<String, List<String>> recent = <String, List<String>>{};

  @override
  void initState() {
    super.initState();
    filter.addListener(_onFilterChanged);
  }

  void _onFilterChanged() {
    recent[filter.text] = <String>[filter.text];
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(child: ListView(shrinkWrap: true, children: const [Text('a')])),
        Opacity(opacity: 0.5, child: Container(color: Colors.blueGrey, height: 8)),
        ListView(shrinkWrap: true, children: const [Text('b')]),
      ],
    );
  }
}
''';

Issue _first(List<Issue> issues, String code) =>
    issues.firstWhere((i) => i.rule.code == code);

void main() {
  final issues =
      analyzeSource(relPath: 'lib/orders_page.dart', source: _screen);

  test('removeListener is carried by the dispose() that MEM001 creates', () {
    // This class has no dispose() yet, so the removal travels with the override
    // MEM001 adds rather than being a second, competing insertion.
    final listener = _first(issues, 'MEM002');
    expect(listener.fixable, isFalse);
    expect(listener.skipEn, contains('MEM001'));

    final disposeFix = _first(issues, 'MEM001').fix;
    expect(disposeFix, isNotNull);
    final text = disposeFix!.edits.map((e) => e.replacement).join();
    expect(text, contains('filter.removeListener(_onFilterChanged);'));
  });

  test('removeListener is added on its own when dispose() already exists', () {
    const source = '''
class _A extends State<_A> {
  final TextEditingController filter = TextEditingController();
  void initState() { filter.addListener(_onFilterChanged); }
  void _onFilterChanged() {}
  @override
  void dispose() {
    filter.dispose();
    super.dispose();
  }
}
''';
    final local = analyzeSource(relPath: 'lib/a.dart', source: source);
    final listener = _first(local, 'MEM002');
    expect(listener.fixable, isTrue);
    expect(listener.fix!.edits.single.replacement,
        contains('filter.removeListener(_onFilterChanged);'));
  });

  test('a growing cache gets a bound after each write', () {
    final fix = _first(issues, 'MEM004').fix;
    expect(fix, isNotNull);
    final text = fix!.edits.map((e) => e.replacement).join();
    expect(text,
        contains('if (recent.length > 500) recent.remove(recent.keys.first);'));
  });

  test('shrinkWrap is removed only where the parent bounds the height', () {
    final shrink = issues.where((i) => i.rule.code == 'PERF006').toList();
    expect(shrink, hasLength(2));
    final bounded = shrink.firstWhere((i) => i.fixable);
    final unbounded = shrink.firstWhere((i) => !i.fixable);
    expect(bounded.snippet, contains('ListView'));
    expect(unbounded.skipEn, contains('bounds its height'));
  });

  test('Opacity over a plain colour becomes withValues', () {
    final fix = _first(issues, 'PERF007').fix;
    expect(fix, isNotNull);
    final replacement = fix!.edits.single.replacement;
    expect(replacement, contains('Colors.blueGrey.withValues(alpha: 0.5)'));
    expect(replacement, isNot(contains('Opacity')));
  });

  test('the class gets one dispose carrying both the close and the removal',
      () {
    final fix = _first(issues, 'MEM001').fix;
    expect(fix, isNotNull);
    final text = fix!.edits.map((e) => e.replacement).join();
    expect(text, contains('filter.dispose();'));
    expect(text, contains('filter.removeListener(_onFilterChanged);'));
    expect(text, contains('super.dispose();'));
  });
}
