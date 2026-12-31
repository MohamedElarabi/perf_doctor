import 'package:perf_doctor/perf_doctor.dart';
import 'package:test/test.dart';

/// A fixture shaped like the JSON the widget inspector returns: `description`
/// is the widget's short name, `creationLocation` is {file, line, column}.
/// This is a fixture, not a capture from a running app.
const _tree = '''
{
  "description": "Root",
  "children": [
    {
      "description": "MaterialApp",
      "children": [
        {
          "description": "HomePage",
          "creationLocation": {"file": "file:///work/app/lib/home_page.dart", "line": 12, "column": 7},
          "children": [
            {
              "description": "Text",
              "creationLocation": {"file": "file:///work/app/lib/home_page.dart", "line": 44, "column": 9}
            },
            {
              "description": "Text",
              "creationLocation": {"file": "file:///work/app/lib/home_page.dart", "line": 51, "column": 9}
            },
            {
              "description": "Padding",
              "creationLocation": {"file": "file:///work/app/lib/home_page.dart", "line": 47, "column": 9}
            }
          ]
        }
      ]
    }
  ]
}
''';

void main() {
  test('keeps the first location for each widget and drops framework widgets',
      () {
    final locations = parseInspectorTree(_tree);
    expect(locations.keys, containsAll(['HomePage', 'Text', 'Padding']));
    expect(locations.containsKey('MaterialApp'), isFalse,
        reason: 'no creation location');
    expect(locations['Text']!.address, 'lib/home_page.dart:44');
    expect(locations['Padding']!.line, 47);
  });

  test('an unparsable response yields no attribution instead of an exception',
      () {
    expect(parseInspectorTree('not json'), isEmpty);
  });
}
