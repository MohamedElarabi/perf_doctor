import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../model/issue.dart';
import '../util/localized.dart';

/// Rules a team writes for itself, without forking the tool.
///
/// Two ways in, because two kinds of rule exist:
///
///  * declarative, in `.perf_doctor/rules.json`: a pattern, a message, a
///    severity. Enough for the house rules every team has ("never call
///    print()", "no Color(0xFF...) outside theme.dart").
///  * programmatic, by implementing [CustomRule] and passing it to
///    `scanProject(extraRules: [...])` from a Dart program. Enough for a rule
///    that needs to look at more than one line.
///
/// A custom rule is reported with the same schema as a built-in one, so it goes
/// through the same renderer, the same baseline and the same CI comment.
abstract class CustomRule {
  /// Rule code, used in reports, suppression and baselines. Keep it stable.
  String get code;

  Loc get title;

  /// high, medium or low.
  String get severity;

  /// Why this matters, in the team's own words.
  Loc get why;

  /// Findings for one file. Returning nothing is normal.
  List<CustomHit> check(String relativePath, String source, List<String> lines);
}

class CustomHit {
  CustomHit({required this.line, this.column, this.detail});

  final int line;
  final int? column;
  final String? detail;
}

/// One rule read from a JSON file.
class DeclarativeRule extends CustomRule {
  DeclarativeRule({
    required this.code,
    required this.title,
    required this.why,
    required this.severity,
    required this.pattern,
    this.filePattern,
    this.maxHits = 20,
  }) : _regex = RegExp(pattern);

  @override
  final String code;
  @override
  final Loc title;
  @override
  final Loc why;
  @override
  final String severity;
  final String pattern;

  /// Only files whose path matches this regex are checked.
  final String? filePattern;
  final int maxHits;
  final RegExp _regex;

  static DeclarativeRule fromJson(Map<String, Object?> json, int index) {
    String loc(Object? value, String lang) {
      if (value is Map) return (value[lang] ?? value['en'] ?? '').toString();
      return value?.toString() ?? '';
    }

    final code = json['code']?.toString();
    final pattern = json['pattern']?.toString();
    if (code == null || code.isEmpty) {
      throw FormatException('rule #${index + 1} has no "code"');
    }
    if (pattern == null || pattern.isEmpty) {
      throw FormatException('rule $code has no "pattern"');
    }
    final severity = json['severity']?.toString() ?? 'medium';
    if (!const ['high', 'medium', 'low'].contains(severity)) {
      throw FormatException(
          'rule $code has severity "$severity"; use high, medium or low');
    }
    try {
      RegExp(pattern);
    } on FormatException catch (e) {
      throw FormatException(
          'rule $code has a pattern that does not compile: ${e.message}');
    }
    return DeclarativeRule(
      code: code,
      title: Loc(loc(json['title'], 'en'), loc(json['title'], 'ar')),
      why: Loc(loc(json['why'] ?? json['message'], 'en'),
          loc(json['why'] ?? json['message'], 'ar')),
      severity: severity,
      pattern: pattern,
      filePattern: json['file']?.toString(),
      maxHits: (json['maxHits'] as num?)?.toInt() ?? 20,
    );
  }

  @override
  List<CustomHit> check(
      String relativePath, String source, List<String> lines) {
    final filePattern = this.filePattern;
    if (filePattern != null && !RegExp(filePattern).hasMatch(relativePath)) {
      return const [];
    }
    final hits = <CustomHit>[];
    for (var i = 0; i < lines.length; i++) {
      final match = _regex.firstMatch(lines[i]);
      if (match == null) continue;
      hits.add(CustomHit(
        line: i + 1,
        column: match.start + 1,
        detail: lines[i].trim(),
      ));
      if (hits.length >= maxHits) break;
    }
    return hits;
  }
}

/// Reads `.perf_doctor/rules.json` (or the path given), returning the rules and
/// anything that was wrong with the file.
({List<CustomRule> rules, List<Loc> notes}) readCustomRules(
    String? path, String root) {
  final file = path != null
      ? File(path)
      : File(p.join(root, '.perf_doctor', 'rules.json'));
  if (!file.existsSync()) return (rules: const [], notes: const []);
  final notes = <Loc>[];
  try {
    final json = jsonDecode(file.readAsStringSync());
    final list = json is Map ? json['rules'] : json;
    if (list is! List) {
      return (
        rules: const [],
        notes: [
          Loc('${file.path} has no "rules" array, so no custom rule was loaded.',
              '${file.path} مفيش فيه مصفوفة "rules"، فمفيش قاعدة مخصصة اتحمّلت.')
        ]
      );
    }
    final rules = <CustomRule>[];
    for (var i = 0; i < list.length; i++) {
      final item = list[i];
      if (item is! Map) continue;
      try {
        rules.add(DeclarativeRule.fromJson(item.cast<String, Object?>(), i));
      } on FormatException catch (e) {
        notes.add(Loc('Skipped a custom rule: ${e.message}',
            'قاعدة مخصصة اتجاهلت: ${e.message}'));
      }
    }
    return (rules: rules, notes: notes);
  } on FormatException catch (e) {
    return (
      rules: const [],
      notes: [
        Loc('${file.path} is not valid JSON, so no custom rule was loaded: ${e.message}',
            '${file.path} مش JSON صحيح، فمفيش قاعدة مخصصة اتحمّلت: ${e.message}')
      ]
    );
  }
}

/// Runs custom rules over a project and returns them as ordinary issues.
///
/// They go through the same pipeline as a built-in rule: suppression, the
/// baseline, SARIF, the CI comment. A custom rule that behaved differently from
/// a built-in one would be a second tool inside this one.
List<Issue> runCustomRules(List<CustomRule> rules, String root) {
  if (rules.isEmpty) return const [];
  final out = <Issue>[];
  final lib = Directory(p.join(root, 'lib'));
  if (!lib.existsSync()) return const [];
  for (final entity in lib.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    final relative = p.relative(entity.path, from: root);
    final source = entity.readAsStringSync();
    final lines = source.split('\n');
    for (final rule in rules) {
      for (final hit in rule.check(relative, source, lines)) {
        out.add(Issue(
          rule: Rule(
            code: rule.code,
            category: Category.performance,
            severity: switch (rule.severity) {
              'high' => Severity.high,
              'low' => Severity.low,
              _ => Severity.medium,
            },
            titleEn: rule.title.en,
            titleAr: rule.title.ar,
            whyEn: rule.why.en,
            whyAr: rule.why.ar,
            fixEn: rule.why.en,
            fixAr: rule.why.ar,
            autoFixable: false,
          ),
          file: relative,
          line: hit.line,
          column: hit.column ?? 1,
          snippet: hit.detail ?? '',
        ));
      }
    }
  }
  return out;
}
