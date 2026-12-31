/// Core models shared by the scanner, the fixer and the report writer.
library;

import 'finding.dart';

/// How much an issue matters. Used to order the report and to gate CI.
enum Severity { high, medium, low, info }

const Map<Severity, String> severityEn = {
  Severity.high: 'high',
  Severity.medium: 'medium',
  Severity.low: 'low',
  Severity.info: 'info',
};

const Map<Severity, String> severityAr = {
  Severity.high: 'خطير',
  Severity.medium: 'متوسط',
  Severity.low: 'بسيط',
  Severity.info: 'معلومة',
};

/// Which part of the product a rule belongs to.
enum Category { memory, performance, build, size }

/// A single text replacement inside one file.
class TextEdit {
  const TextEdit(this.offset, this.length, this.replacement);

  final int offset;
  final int length;
  final String replacement;

  int get end => offset + length;

  @override
  String toString() => 'TextEdit($offset..$end -> ${replacement.length} chars)';
}

/// A file that the fixer moves out of the way instead of deleting it.
class FileMove {
  const FileMove(this.from, this.to);
  final String from;
  final String to;
}

/// A file the fixer creates (a release build script, for example).
class CreatedFile {
  const CreatedFile(this.path, this.content);
  final String path;
  final String content;
}

/// The mechanical change that resolves one issue.
class Fix {
  const Fix({
    required this.edits,
    required this.summaryEn,
    required this.summaryAr,
    this.moves = const [],
    this.createdFiles = const [],
  });

  final List<TextEdit> edits;
  final String summaryEn;
  final String summaryAr;
  final List<FileMove> moves;
  final List<CreatedFile> createdFiles;
}

/// A rule: what it looks for, why it matters, and how it is repaired.
class Rule {
  const Rule({
    required this.code,
    required this.category,
    required this.severity,
    required this.titleEn,
    required this.titleAr,
    required this.whyEn,
    required this.whyAr,
    required this.fixEn,
    required this.fixAr,
    required this.autoFixable,
  });

  final String code;
  final Category category;
  final Severity severity;
  final String titleEn;
  final String titleAr;
  final String whyEn;
  final String whyAr;
  final String fixEn;
  final String fixAr;
  final bool autoFixable;

  /// How sure the rule is, per rule. A rule that reasons from a name, a
  /// whitelist of calls or a pattern that a runtime could satisfy says so, so a
  /// reader knows which findings were proven from the code and which were
  /// reasoned about.
  Confidence get confidence => ruleConfidence[code] ?? Confidence.proven;
}

/// Rules that do not prove their finding outright.
///
/// Everything not listed here is [Confidence.proven]: the defect is read
/// directly off the syntax tree (a controller field with no dispose call, a
/// setState inside build, a gradle flag that is not there).
const Map<String, Confidence> ruleConfidence = {
  // The call is real, the "heavy" judgement is a whitelist of names.
  'PERF002': Confidence.likely,
  'PERF010': Confidence.likely,
  // Sync I/O is proven; that it matters for this screen is an inference.
  'PERF008': Confidence.likely,
  // Whether the client already sets a timeout is not visible from the call.
  'PERF009': Confidence.likely,
  // Full-size decode is proven; whether it is drawn smaller is not.
  'PERF003': Confidence.likely,
  'PERF004': Confidence.likely,
  // The cache bound is read from the constructor, so a bound set elsewhere
  // cannot be seen.
  'MEM003': Confidence.likely,
};

/// One finding: a rule, an address, and (when possible) the repair.
class Issue {
  const Issue({
    required this.rule,
    required this.file,
    required this.line,
    required this.column,
    required this.snippet,
    this.fix,
    this.detailEn,
    this.detailAr,
    this.skipEn,
    this.skipAr,
  });

  final Rule rule;

  /// Path relative to the scanned project root.
  final String file;
  final int line;
  final int column;
  final String snippet;
  final Fix? fix;

  /// Occurrence-specific text, when the rule needs to name the symbol.
  final String? detailEn;
  final String? detailAr;

  /// Why this occurrence was left alone, when the rule can usually fix it.
  final String? skipEn;
  final String? skipAr;

  bool get fixable => fix != null;

  String get address => '$file:$line';
}
