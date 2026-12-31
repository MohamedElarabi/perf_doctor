import '../fixes/apply.dart';
import '../model/finding.dart';
import '../model/issue.dart';
import '../scanner/scanner.dart';
import '../util/localized.dart';
import 'renderer.dart';

/// Scan findings, in the one shape every command now uses.
Report scanReport(ScanResult scan, {ApplyResult? fixResult}) {
  final findings = [for (final i in scan.issues) issueToFinding(i)];
  final fixable = findings.where((f) => f.fixAvailable).length;
  return Report(
    command: 'scan',
    titleEn: 'perf_doctor report',
    titleAr: 'تقرير perf_doctor',
    root: scan.root,
    summary: [
      Loc('Files scanned: ${scan.filesScanned}',
          'الملفات المفحوصة: ${scan.filesScanned}'),
      Loc('Issues: ${findings.length} · auto-fixable: $fixable',
          'النتائج: ${findings.length} · قابلة للإصلاح: $fixable'),
      if (scan.suppressed.isNotEmpty)
        Loc('Suppressed by an ignore rule: ${scan.suppressed.length}',
            'متجاهَلة بقاعدة ignore: ${scan.suppressed.length}'),
    ],
    findings: findings,
    sections: [
      if (fixResult != null && fixResult.changes.isNotEmpty)
        _fixSection(fixResult),
    ],
    notes: [...scan.notes, ...?fixResult?.notes],
    facts: {
      'filesScanned': scan.filesScanned,
      'issueCount': findings.length,
      'autoFixable': fixable,
      'suppressed': scan.suppressed.length,
    },
  );
}

/// One issue, mapped onto the shared schema. The rule's own words become the
/// evidence, so a reader sees the same text in the report and in JSON.
Finding issueToFinding(Issue i) => Finding(
      id: i.rule.code,
      type: i.rule.category.name,
      severity: i.rule.severity.name,
      confidence: i.rule.confidence,
      location: Location(file: i.file, line: i.line, column: i.column),
      evidence: {
        'title': Loc(i.rule.titleEn, i.rule.titleAr),
        'why': Loc(i.rule.whyEn, i.rule.whyAr),
        if (i.detailEn != null)
          'detail': Loc(i.detailEn!, i.detailAr ?? i.detailEn!),
        if (i.skipEn != null)
          'leftAlone': Loc(i.skipEn!, i.skipAr ?? i.skipEn!),
        'snippet': i.snippet,
      },
      recommendation: Loc(i.rule.fixEn, i.rule.fixAr),
      fixAvailable: i.fixable,
    );

ReportSection _fixSection(ApplyResult fix) {
  final b = StringBuffer();
  for (final c in fix.changes) {
    b.writeln('### `${c.path}`');
    b.writeln();
    b.writeln('```diff');
    b.writeln(c.diff);
    b.writeln('```');
    b.writeln();
  }
  final undoRoot = fix.root;
  if (fix.backupDir != null) {
    b.writeln('- Backup: `${fix.backupDir}` · undo with '
        '`perf_doctor undo ${undoRoot ?? ''}`');
    b.writeln();
  }
  final bAr = StringBuffer();
  for (final c in fix.changes) {
    bAr.writeln('### `${c.path}`');
    bAr.writeln();
    bAr.writeln('```diff');
    bAr.writeln(c.diff);
    bAr.writeln('```');
    bAr.writeln();
  }
  if (fix.backupDir != null) {
    bAr.writeln('- نسخة احتياطية: `${fix.backupDir}` · للرجوع: '
        '`perf_doctor undo ${undoRoot ?? ''}`');
    bAr.writeln();
  }
  return ReportSection(
    titleEn: fix.dryRun ? 'Proposed changes (dry run)' : 'Changes written',
    titleAr: fix.dryRun ? 'التغييرات المقترحة (تجربة)' : 'التغييرات المكتوبة',
    bodyEn: b.toString(),
    bodyAr: bAr.toString(),
  );
}

/// Kept so the CLI and the tests have one entry point per format.
String renderMarkdown(ScanResult scan,
        {required bool arabic, ApplyResult? fixResult}) =>
    renderReport(scanReport(scan, fixResult: fixResult), arabic: arabic);

Map<String, Object?> renderJson(ScanResult scan, {ApplyResult? fixResult}) =>
    reportJson(scanReport(scan, fixResult: fixResult));
