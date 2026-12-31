import 'dart:io';

import 'package:path/path.dart' as p;

import '../fixes/diff.dart';
import '../model/issue.dart';
import '../report/renderer.dart';
import '../scanner/scanner.dart';
import '../util/localized.dart';
import '../model/finding.dart';

/// Patches for the findings `fix` refuses to touch.
///
/// The fixer only applies changes it can prove: an edit it can make mechanically
/// and re-parse. Everything else - a listener whose callback it cannot name, a
/// network call that needs a timeout the app should choose, a cache bound that
/// depends on the product - becomes a proposal here: a unified diff, written to
/// `.perf_doctor/patches/`, never applied. The developer reads it and decides.
class PatchProposal {
  PatchProposal({
    required this.rule,
    required this.file,
    required this.line,
    required this.reason,
    required this.diff,
  });

  final String rule;
  final String file;
  final int line;

  /// Why this is a proposal and not a fix.
  final Loc reason;
  final String diff;

  String get fileName =>
      '$rule-${p.basenameWithoutExtension(file)}-$line.patch';
}

/// Builds proposals for the issues that have a known shape but no safe automatic
/// edit. Returns an empty list when there is nothing to propose, and says why in
/// [notes].
List<PatchProposal> buildPatches(
  ScanResult scan,
  String root, {
  List<Loc>? notes,
}) {
  final out = <PatchProposal>[];
  final byFile = <String, List<Issue>>{};
  for (final issue in scan.issues) {
    if (issue.fix != null) continue; // fix already handles these
    byFile.putIfAbsent(issue.file, () => []).add(issue);
  }

  for (final entry in byFile.entries) {
    final file = File(p.join(root, entry.key));
    if (!file.existsSync()) continue;
    final source = file.readAsStringSync();
    final lines = source.split('\n');

    for (final issue in entry.value) {
      final proposal = _propose(issue, entry.key, lines, source);
      if (proposal != null) out.add(proposal);
    }
  }

  if (out.isEmpty) {
    notes?.add(const Loc(
        'Nothing to propose: every finding either has a proven automatic fix or no safe '
            'edit shape.',
        'مفيش حاجة نقترحها: كل نتيجة إما ليها إصلاح تلقائي مؤكد أو ملهاش شكل تعديل آمن.'));
  }
  return out;
}

PatchProposal? _propose(
    Issue issue, String file, List<String> lines, String source) {
  final lineIndex = issue.line - 1;
  if (lineIndex < 0 || lineIndex >= lines.length) return null;
  final line = lines[lineIndex];

  switch (issue.rule.code) {
    // A listener whose callback the fixer cannot name: propose removing it in
    // dispose with the name taken from the call site.
    case 'MEM002':
      final match = RegExp(r'(\w+)\.addListener\(([^)]+)\)').firstMatch(line);
      if (match == null) return null;
      final target = match.group(1)!;
      final callback = match.group(2)!.trim();
      final edited = [...lines];
      final disposeIndex = edited.indexWhere((l) =>
          l.trim() == 'void dispose() {' || l.trim() == '@override' && false);
      if (disposeIndex < 0) return null;
      edited.insert(disposeIndex + 1, '    $target.removeListener($callback);');
      return PatchProposal(
        rule: issue.rule.code,
        file: file,
        line: issue.line,
        reason: const Loc(
          'Proposal only: the tool can see the callback name here, but it cannot prove the '
              'listener is not needed after this screen. Review the removal before taking it.',
          'اقتراح فقط: الأداة شايفة اسم الكولباك هنا، بس مش تقدر تثبت إن المستمع مش محتاج بعد '
              'الشاشة دي. راجع الإزالة قبل ما تاخدها.',
        ),
        diff: unifiedDiff(file, source, edited.join('\n')),
      );

    // A network call with no timeout: propose adding one, with a value the team
    // should confirm.
    case 'PERF009':
      if (!line.contains('.get(') && !line.contains('.post(')) return null;
      final edited = [...lines];
      edited[lineIndex] = line.replaceFirst(
          RegExp(r'\);\s*$'), ', timeout: const Duration(seconds: 10));');
      if (edited[lineIndex] == line) return null;
      return PatchProposal(
        rule: issue.rule.code,
        file: file,
        line: issue.line,
        reason: const Loc(
          'Proposal only: 10 seconds is a guess, not a measurement. Confirm the value with the '
              'endpoint owner before applying.',
          'اقتراح فقط: 10 ثواني تخمين مش قياس. أكّد الرقم مع صاحب الـendpoint قبل التطبيق.',
        ),
        diff: unifiedDiff(file, source, edited.join('\n')),
      );

    // A cache with no bound: propose a bound the product has to agree on.
    case 'MEM003':
      final match = RegExp(r'maxNrOfCacheObjects:\s*null').firstMatch(line);
      if (match == null) return null;
      final edited = [...lines];
      edited[lineIndex] = line.replaceFirst(
          'maxNrOfCacheObjects: null', 'maxNrOfCacheObjects: 200');
      return PatchProposal(
        rule: issue.rule.code,
        file: file,
        line: issue.line,
        reason: const Loc(
          'Proposal only: 200 entries is a starting point. The right bound depends on what the '
              'app caches and how large those objects are.',
          'اقتراح فقط: 200 مدخل نقطة بداية. الحد الصح بيعتمد على التطبيق بيكاش إيه وحجم '
              'الكائنات.',
        ),
        diff: unifiedDiff(file, source, edited.join('\n')),
      );
  }
  return null;
}

/// Writes the proposals under `.perf_doctor/patches/` and returns their paths.
/// Nothing is applied: these are files to read and decide on.
List<String> writePatches(List<PatchProposal> proposals, String root) {
  final dir = Directory(p.join(root, '.perf_doctor', 'patches'));
  if (proposals.isEmpty) return const [];
  dir.createSync(recursive: true);
  final written = <String>[];
  for (final proposal in proposals) {
    final header = [
      '# perf_doctor proposal, not applied',
      '# rule: ${proposal.rule}',
      '# file: ${proposal.file}:${proposal.line}',
      '# why this is a proposal: ${proposal.reason.en}',
      '# apply with: git apply ${proposal.fileName}',
      '',
    ].join('\n');
    final file = File(p.join(dir.path, proposal.fileName));
    // A unified diff must end with a newline, or the last context line reads as
    // "no newline at end of file" and git apply refuses the patch.
    final diff =
        proposal.diff.endsWith('\n') ? proposal.diff : '${proposal.diff}\n';
    file.writeAsStringSync('$header$diff');
    written.add(file.path);
  }
  return written;
}

/// The report for a patch run: proposals listed, with their reasons, and a
/// statement that nothing was applied.
Report patchReport(List<PatchProposal> proposals, {required String root}) {
  final findings = <Finding>[
    for (final p0 in proposals)
      Finding(
        id: p0.rule,
        type: 'patch',
        severity: 'info',
        confidence: Confidence.likely,
        location: Location(file: p0.file, line: p0.line),
        recommendation: p0.reason,
        evidence: {
          'title': Loc('Proposal for ${p0.rule}', 'اقتراح لـ${p0.rule}'),
          'detail': Loc('Written to .perf_doctor/patches/${p0.fileName}',
              'اتكتب في .perf_doctor/patches/${p0.fileName}'),
        },
        fixAvailable: false,
      )
  ];
  return Report(
    command: 'patch',
    titleEn: 'Proposed patches (none applied)',
    titleAr: 'باتشات مقترحة (ولا واحد اتطبق)',
    root: root,
    summary: [
      Loc('Proposals: ${proposals.length}', 'الاقتراحات: ${proposals.length}'),
      Loc('Nothing was applied. Each file is a unified diff to read and decide on.',
          'مفيش حاجة اتطبقت. كل ملف diff تقراه وتقرر.'),
    ],
    findings: findings,
    sections: [
      ReportSection(
        titleEn: 'Diffs',
        titleAr: 'الفروقات',
        bodyEn: proposals.isEmpty
            ? 'No proposals.\n'
            : proposals
                .map((p0) => '### `${p0.file}:${p0.line}` · ${p0.rule}\n\n'
                    'Why a proposal: ${p0.reason.en}\n\n```diff\n${p0.diff}```\n')
                .join('\n'),
        bodyAr: proposals.isEmpty
            ? 'مفيش اقتراحات.\n'
            : proposals
                .map((p0) => '### `${p0.file}:${p0.line}` · ${p0.rule}\n\n'
                    'ليه اقتراح: ${p0.reason.ar}\n\n```diff\n${p0.diff}```\n')
                .join('\n'),
      ),
    ],
    facts: {'proposals': proposals.length, 'applied': 0},
  );
}
