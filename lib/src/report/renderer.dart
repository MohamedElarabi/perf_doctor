/// The one place a report becomes text or JSON.
///
/// Every command builds a [Report] and hands it here. No command formats its
/// own output, so the markdown (English and Arabic), the JSON contract, and
/// SARIF all stay in step when a field is added.
library;

import 'dart:convert';

import '../model/finding.dart';
import '../util/localized.dart';

/// The ruleset this build of the tool implements. Stored with every report and
/// baseline so a comparison can refuse to compare across a ruleset change.
const String rulesetVersion = 'perf_doctor-rules/2026-12-31.1';

/// A block of the report that is not a finding: a breakdown table, a list of
/// commands, a per-screen table. Both languages are produced up front so the
/// Arabic report never falls back to English.
class ReportSection {
  const ReportSection({
    required this.titleEn,
    required this.titleAr,
    required this.bodyEn,
    required this.bodyAr,
  });

  final String titleEn;
  final String titleAr;
  final String bodyEn;
  final String bodyAr;

  Map<String, Object?> toJson() => {
        'title': Loc(titleEn, titleAr).toJson(),
        'body': Loc(bodyEn, bodyAr).toJson(),
      };
}

class Report {
  Report({
    required this.command,
    required this.titleEn,
    required this.titleAr,
    this.root,
    this.summary = const [],
    this.findings = const [],
    this.sections = const [],
    this.notes = const [],
    this.facts = const {},
    this.showFindingTable = true,
  });

  final String command;
  final String titleEn;
  final String titleAr;
  final String? root;

  /// Short bullet lines under the title: what was analysed, how much was found.
  final List<Loc> summary;
  final List<Finding> findings;
  final List<ReportSection> sections;
  final List<Loc> notes;

  /// Machine facts for JSON: counts, versions, exit-relevant numbers.
  final Map<String, Object?> facts;

  /// Whether to print the generic findings table. Commands that render their
  /// findings as their own ranked table (size) set this false, but still emit
  /// the findings in JSON.
  final bool showFindingTable;
}

String renderReport(Report report, {required bool arabic}) {
  final b = StringBuffer();
  b.writeln('# ${arabic ? report.titleAr : report.titleEn}');
  b.writeln();
  if (report.root != null) {
    b.writeln('- ${arabic ? 'المشروع' : 'Project'}: `${report.root}`');
  }
  for (final line in report.summary) {
    b.writeln('- ${arabic ? line.ar : line.en}');
  }
  b.writeln();

  final findings = [...report.findings]
    ..sort((a, b) => a.rank.compareTo(b.rank));
  if (report.showFindingTable && findings.isNotEmpty) {
    b.writeln('## ${arabic ? 'النتائج' : 'Findings'}');
    b.writeln();
    b.writeln(arabic
        ? '| # | النوع | الخطورة | الثقة | المكان | التوصية |'
        : '| # | Type | Severity | Confidence | Where | Recommendation |');
    b.writeln('|---|---|---|---|---|---|');
    for (var i = 0; i < findings.length; i++) {
      final f = findings[i];
      final where = f.location?.address ??
          (f.screen != null
              ? '${arabic ? 'شاشة' : 'screen'} ${f.screen}'
              : '-');
      final rec = arabic ? f.recommendation.ar : f.recommendation.en;
      b.writeln('| ${i + 1} | ${f.type} | ${f.severity} | '
          '${arabic ? confidenceAr[f.confidence] : confidenceEn[f.confidence]} | '
          '`$where` | ${_oneLine(rec)} |');
    }
    b.writeln();
  }

  for (final f in findings) {
    final detail = _findingDetail(f, arabic: arabic);
    if (detail.isEmpty) continue;
    b.writeln(detail);
  }

  for (final s in report.sections) {
    final body = arabic ? s.bodyAr : s.bodyEn;
    if (body.trim().isEmpty) continue;
    b.writeln('## ${arabic ? s.titleAr : s.titleEn}');
    b.writeln();
    b.write(body.endsWith('\n') ? body : '$body\n');
    b.writeln();
  }

  if (report.notes.isNotEmpty) {
    b.writeln('## ${arabic ? 'ملاحظات' : 'Notes'}');
    b.writeln();
    for (final n in report.notes) {
      b.writeln('- ${arabic ? n.ar : n.en}');
    }
    b.writeln();
  }
  return b.toString();
}

/// The block under the table for one finding: what was found, why, and what to
/// do. Only the evidence a rule chose to record is printed, so nothing is
/// invented for a finding that has no file.
String _findingDetail(Finding f, {required bool arabic}) {
  String? text(String key) {
    final v = f.evidence[key];
    if (v is Loc) return arabic ? v.ar : v.en;
    return null;
  }

  final title = text('title');
  final why = text('why');
  final detail = text('detail');
  final leftAlone = text('leftAlone');
  if (title == null && why == null && detail == null && leftAlone == null) {
    return '';
  }
  final b = StringBuffer();
  final where = f.location?.address;
  final head = [
    if (where != null) '`$where`',
    '**${f.id}**',
    if (title != null) title,
  ].join(' · ');
  b.writeln('### $head');
  b.writeln();
  final conf = arabic ? confidenceAr[f.confidence] : confidenceEn[f.confidence];
  b.writeln('- ${arabic ? 'الثقة' : 'Confidence'}: $conf');
  if (why != null) b.writeln('- ${arabic ? 'ليه' : 'Why'}: $why');
  if (detail != null) b.writeln('- ${arabic ? 'التفاصيل' : 'Detail'}: $detail');
  if (leftAlone != null) {
    b.writeln('- ${arabic ? 'مش هتتصلح لوحدها' : 'Left alone'}: $leftAlone');
  }
  b.writeln();
  return b.toString();
}

String _oneLine(String s) => s.replaceAll('\n', ' ').trim();

/// Machine-readable report: the same findings, in both languages for everything
/// a person reads, plain values for machine facts.
Map<String, Object?> reportJson(Report report) => {
      'tool': 'perf_doctor',
      'command': report.command,
      'ruleset': rulesetVersion,
      if (report.root != null) 'root': report.root,
      ...report.facts,
      'findings': [for (final f in report.findings) f.toJson()],
      'sections': [for (final s in report.sections) s.toJson()],
      'notes': Loc.listToJson(report.notes),
    };

String encodeJson(Object? value) =>
    const JsonEncoder.withIndent('  ').convert(value);

/// SARIF 2.1.0, for GitHub code scanning and GitLab's SAST report.
///
/// Only findings with a file location become SARIF results: the format is built
/// around source locations, and inventing one for a size cause would be worse
/// than leaving it to the JSON report.
Map<String, Object?> sarifReport(Report report, {String? uriBase}) {
  final withLocation =
      report.findings.where((f) => f.location != null).toList();
  final ruleIds = <String>{for (final f in withLocation) f.id};
  return {
    'version': '2.1.0',
    r'$schema': 'https://json.schemastore.org/sarif-2.1.0.json',
    'runs': [
      {
        'tool': {
          'driver': {
            'name': 'perf_doctor',
            'informationUri': 'https://pub.dev/packages/perf_doctor',
            'rules': [
              for (final id in ruleIds)
                {
                  'id': id,
                  'name': id,
                  'shortDescription': {
                    'text': _ruleTitle(report, id),
                  },
                  'help': {
                    'text': _ruleRecommendation(report, id),
                  },
                }
            ],
          }
        },
        'results': [
          for (final f in withLocation)
            {
              'ruleId': f.id,
              'level': _sarifLevel(f.severity),
              'message': {
                'text': '${f.recommendation.en}'
                    '${f.confidence == Confidence.proven ? '' : ' (${confidenceEn[f.confidence]})'}',
              },
              'locations': [
                {
                  'physicalLocation': {
                    'artifactLocation': {'uri': f.location!.file},
                    'region': {
                      'startLine': f.location!.line,
                      if (f.location!.column != null)
                        'startColumn': f.location!.column,
                    },
                  }
                }
              ],
              'properties': {
                'confidence': f.confidence.name,
                'type': f.type,
                'fixAvailable': f.fixAvailable,
                if (f.screen != null) 'screen': f.screen,
              },
            }
        ],
      }
    ],
  };
}

String _ruleTitle(Report report, String id) {
  for (final f in report.findings) {
    if (f.id != id) continue;
    final t = f.evidence['title'];
    if (t is Loc) return t.en;
  }
  return id;
}

String _ruleRecommendation(Report report, String id) {
  for (final f in report.findings) {
    if (f.id == id) return f.recommendation.en;
  }
  return '';
}

String _sarifLevel(String severity) => switch (severity) {
      'high' => 'error',
      'medium' => 'warning',
      'low' => 'note',
      _ => 'none',
    };
