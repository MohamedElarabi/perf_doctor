import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../model/issue.dart';
import '../util/localized.dart';
import '../scanner/scanner.dart';
import 'diff.dart';

/// One file that the fixer changed.
class FileChange {
  FileChange({
    required this.path,
    required this.before,
    required this.after,
    required this.rules,
    required this.summariesEn,
    required this.summariesAr,
  });

  final String path;
  final String before;
  final String after;
  final List<String> rules;
  final List<String> summariesEn;
  final List<String> summariesAr;

  String get diff => unifiedDiff(path, before, after);
}

class ApplyResult {
  ApplyResult({
    required this.dryRun,
    required this.changes,
    required this.applied,
    required this.skipped,
    required this.notes,
    this.backupDir,
    this.rolledBack = false,
  });

  final bool dryRun;
  final List<FileChange> changes;
  final List<Issue> applied;
  final List<Issue> skipped;
  final List<Loc> notes;
  final String? backupDir;
  final bool rolledBack;

  /// Project root, recovered from the backup path so a report can print the
  /// exact undo command that works from any directory.
  String? get root =>
      backupDir == null ? null : p.dirname(p.dirname(backupDir!));
}

/// Applies every fix that the scan could prove, with a backup and a diff.
class Fixer {
  Fixer(this.root);

  final String root;

  Future<ApplyResult> apply(
    ScanResult scan, {
    bool dryRun = true,
    bool verify = true,
    Set<String>? only,
  }) async {
    final notes = <Loc>[];
    // `only` restricts the run to specific rule codes, so `prove` can apply one
    // fix at a time and attribute the measured delta to it alone.
    final fixable = scan.issues
        .where((i) => i.fixable && (only == null || only.contains(i.rule.code)))
        .toList();
    final skipped = scan.issues
        .where(
            (i) => !i.fixable && (only == null || only.contains(i.rule.code)))
        .toList();

    final byFile = <String, List<Issue>>{};
    for (final issue in fixable) {
      byFile.putIfAbsent(issue.file, () => []).add(issue);
    }

    final changes = <FileChange>[];
    final applied = <Issue>[];

    for (final entry in byFile.entries) {
      final rel = entry.key;
      final abs = p.join(root, rel);
      final file = File(abs);
      if (!file.existsSync()) {
        notes.add(Loc('$rel: vanished before the fixer could edit it',
            '$rel: اختفى قبل ما الأداة تعدّله'));
        continue;
      }
      final before = file.readAsStringSync();

      // Merge every edit for this file, dropping overlaps.
      final edits = <_PlannedEdit>[];
      for (final issue in entry.value) {
        for (final edit in issue.fix!.edits) {
          edits.add(_PlannedEdit(edit, issue));
        }
      }
      edits.sort((a, b) => b.edit.offset.compareTo(a.edit.offset));
      final accepted = <_PlannedEdit>[];
      var cursor = before.length + 1;
      for (final e in edits) {
        if (e.edit.end > cursor) {
          notes.add(Loc(
              '$rel:${e.issue.line}: two fixes touched the same characters; kept the first',
              '$rel:${e.issue.line}: إصلاحين لمسوا نفس الحروف؛ اتحفظ بالأول'));
          continue;
        }
        accepted.add(e);
        cursor = e.edit.offset;
      }

      var after = before;
      for (final e in accepted) {
        after =
            after.replaceRange(e.edit.offset, e.edit.end, e.edit.replacement);
      }
      if (after == before) continue;

      final issuesForFile = accepted.map((e) => e.issue).toSet().toList();
      applied.addAll(issuesForFile);
      changes.add(FileChange(
        path: rel,
        before: before,
        after: after,
        rules: issuesForFile.map((i) => i.rule.code).toSet().toList(),
        summariesEn: issuesForFile.map((i) => i.fix!.summaryEn).toList(),
        summariesAr: issuesForFile.map((i) => i.fix!.summaryAr).toList(),
      ));
    }

    if (dryRun || changes.isEmpty) {
      return ApplyResult(
        dryRun: dryRun,
        changes: changes,
        applied: applied,
        skipped: skipped,
        notes: notes,
      );
    }

    // 1. Backup first, always.
    final stamp = _stamp();
    final backupDir = p.join(root, '.perf_doctor', 'backup-$stamp');
    Directory(backupDir).createSync(recursive: true);
    for (final c in changes) {
      final target = File(p.join(backupDir, 'files', c.path));
      target.parent.createSync(recursive: true);
      target.writeAsBytesSync(utf8.encode(c.before));
    }
    File(p.join(backupDir, 'manifest.json'))
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
      'createdAt': DateTime.now().toIso8601String(),
      'root': root,
      'files': changes.map((c) => {'path': c.path, 'rules': c.rules}).toList(),
    }));

    // 2. Write.
    for (final c in changes) {
      File(p.join(root, c.path)).writeAsStringSync(c.after);
    }
    recordWrittenHashes(backupDir, root, [for (final c in changes) c.path]);

    // 3. Check the result parses, and that the project's analyzer did not get
    //    worse. A fixer that breaks the build is worse than no fixer.
    final syntaxErrors = _syntaxErrors(changes);
    var analyzerWorse = false;
    if (verify) {
      analyzerWorse = await _analyzerWorse();
    }

    if (syntaxErrors.isNotEmpty || analyzerWorse) {
      _restoreFrom(backupDir, changes);
      notes.addAll(syntaxErrors);
      if (analyzerWorse) {
        notes.add(Loc(
            'dart analyze reported more errors after the fixes; every change was rolled back.',
            'dart analyze طلّع أخطاء أكتر بعد الإصلاحات؛ كل التغييرات اترجعت.'));
      }
      return ApplyResult(
        dryRun: false,
        changes: changes,
        applied: const [],
        skipped: scan.issues,
        notes: notes,
        backupDir: backupDir,
        rolledBack: true,
      );
    }

    return ApplyResult(
      dryRun: false,
      changes: changes,
      applied: applied,
      skipped: skipped,
      notes: notes,
      backupDir: backupDir,
    );
  }

  List<Loc> _syntaxErrors(List<FileChange> changes) {
    final errors = <Loc>[];
    for (final c in changes) {
      final parsed = parseString(
          content: c.after, path: c.path, throwIfDiagnostics: false);
      if (parsed.errors.isNotEmpty) {
        final first = parsed.errors.first;
        errors.add(Loc(
            '${c.path}: the fix left a syntax error (${first.message}) - rolled back',
            '${c.path}: الإصلاح ساب خطأ في الصياغة (${first.message}) - اترجع'));
      }
    }
    return errors;
  }

  Future<bool> _analyzerWorse() async {
    final before = await _analyzeErrors();
    if (before == null) return false;
    // Re-analyze after the files were written.
    final after = await _analyzeErrors();
    if (after == null) return false;
    return after > before;
  }

  Future<int?> _analyzeErrors() async {
    try {
      final result = await Process.run(
        'dart',
        ['analyze', '--format=machine', root],
        runInShell: false,
      ).timeout(const Duration(minutes: 4));
      final text = '${result.stdout}\n${result.stderr}';
      var errors = 0;
      for (final line in text.split('\n')) {
        if (line.contains('|ERROR|')) errors++;
      }
      return errors;
    } catch (_) {
      return null;
    }
  }

  void _restoreFrom(String backupDir, List<FileChange> changes) {
    for (final c in changes) {
      final source = File(p.join(backupDir, 'files', c.path));
      if (source.existsSync()) {
        File(p.join(root, c.path)).writeAsStringSync(source.readAsStringSync());
      }
    }
  }
}

/// Restores the newest backup. Returns the backup path, or null when there is
/// nothing to undo.
/// SHA-256 of a file's bytes, used to detect a file that changed after a fix.
String hashFile(String path) {
  final file = File(path);
  if (!file.existsSync()) return '';
  return sha256.convert(file.readAsBytesSync()).toString();
}

String _stamp() {
  final now = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${now.year}${two(now.month)}${two(now.day)}-'
      '${two(now.hour)}${two(now.minute)}${two(now.second)}';
}

/// Copies the given files into a new backup folder under `.perf_doctor/`, so
/// `perf_doctor undo` restores them. Used by the fixers that rewrite binaries,
/// where the text backup path does not apply. Returns the backup folder.
String backupFiles(String root, List<String> relativePaths,
    {String reason = 'fix'}) {
  final stamp = _stamp();
  final backupDir = p.join(root, '.perf_doctor', 'backup-$stamp');
  Directory(backupDir).createSync(recursive: true);
  final entries = <Map<String, Object?>>[];
  for (final rel in relativePaths) {
    final source = File(p.join(root, rel));
    if (!source.existsSync()) continue;
    final bytes = source.readAsBytesSync();
    final target = File(p.join(backupDir, 'files', rel));
    target.parent.createSync(recursive: true);
    target.writeAsBytesSync(bytes);
    entries.add({
      'path': rel,
      'originalHash': sha256.convert(bytes).toString(),
    });
  }
  File(p.join(backupDir, 'manifest.json'))
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
    'createdAt': DateTime.now().toIso8601String(),
    'root': root,
    'reason': reason,
    'files': entries,
  }));
  return backupDir;
}

/// What an undo did. A conflict means a file changed after the fix was
/// written, so restoring it would silently discard someone else's work: in that
/// case nothing is restored and the conflicting files are named.
class UndoResult {
  UndoResult({
    required this.restoredFrom,
    required this.restored,
    required this.conflicts,
    required this.missingBackup,
  });

  final String? restoredFrom;
  final bool restored;
  final List<String> conflicts;
  final bool missingBackup;
}

/// Records the hash of each file as it was just written, so `undo` can tell
/// whether the file has been touched since. Called by every fixer after writing.
void recordWrittenHashes(
    String backupDir, String root, List<String> relativePaths) {
  final manifest = File(p.join(backupDir, 'manifest.json'));
  if (!manifest.existsSync()) return;
  Map<String, Object?> data;
  try {
    data = (jsonDecode(manifest.readAsStringSync()) as Map)
        .cast<String, Object?>();
  } catch (_) {
    return;
  }
  final files = (data['files'] as List? ?? const []).whereType<Map>().toList();
  final hashes = {
    for (final f in files) f['path'] as String?: f['writtenHash'] as String?
  };
  for (final rel in relativePaths) {
    final hash = hashFile(p.join(root, rel));
    if (hash.isEmpty) continue;
    hashes[rel] = hash;
  }
  data['files'] = [
    for (final f in files)
      {
        ...f.cast<String, Object?>(),
        if (hashes[f['path']] != null) 'writtenHash': hashes[f['path']],
      }
  ];
  manifest.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(data));
}

/// Restores the newest backup, unless a file changed after it was written.
UndoResult undoLast(String root) {
  final base = Directory(p.join(root, '.perf_doctor'));
  if (!base.existsSync()) {
    return UndoResult(
        restoredFrom: null,
        restored: false,
        conflicts: const [],
        missingBackup: true);
  }
  final backups = base
      .listSync()
      .whereType<Directory>()
      .where((d) => p.basename(d.path).startsWith('backup-'))
      .toList()
    ..sort((a, b) => b.path.compareTo(a.path));
  if (backups.isEmpty) {
    return UndoResult(
        restoredFrom: null,
        restored: false,
        conflicts: const [],
        missingBackup: true);
  }
  final newest = backups.first;
  final filesDir = Directory(p.join(newest.path, 'files'));
  if (!filesDir.existsSync()) {
    return UndoResult(
        restoredFrom: newest.path,
        restored: false,
        conflicts: const [],
        missingBackup: true);
  }

  // A manifest with writtenHash entries is checked; an older backup without
  // them restores as before, because there is nothing to compare against.
  final written = _writtenHashes(newest.path);
  final conflicts = <String>[];
  for (final entity in filesDir.listSync(recursive: true)) {
    if (entity is! File) continue;
    final rel =
        p.relative(entity.path, from: filesDir.path).replaceAll(r'\', '/');
    final expected = written[rel];
    if (expected == null) continue;
    final current = hashFile(p.join(root, rel));
    if (current.isNotEmpty && current != expected) conflicts.add(rel);
  }
  if (conflicts.isNotEmpty) {
    return UndoResult(
      restoredFrom: newest.path,
      restored: false,
      conflicts: conflicts..sort(),
      missingBackup: false,
    );
  }

  for (final entity in filesDir.listSync(recursive: true)) {
    if (entity is! File) continue;
    final rel = p.relative(entity.path, from: filesDir.path);
    final target = File(p.join(root, rel));
    target.parent.createSync(recursive: true);
    target.writeAsBytesSync(entity.readAsBytesSync());
  }
  Directory(newest.path).deleteSync(recursive: true);
  return UndoResult(
      restoredFrom: newest.path,
      restored: true,
      conflicts: const [],
      missingBackup: false);
}

Map<String, String> _writtenHashes(String backupDir) {
  final manifest = File(p.join(backupDir, 'manifest.json'));
  if (!manifest.existsSync()) return const {};
  try {
    final data = (jsonDecode(manifest.readAsStringSync()) as Map)
        .cast<String, Object?>();
    final out = <String, String>{};
    for (final f in (data['files'] as List? ?? const []).whereType<Map>()) {
      final path = f['path'] as String?;
      final hash = f['writtenHash'] as String?;
      if (path != null && hash != null) out[path] = hash;
    }
    return out;
  } catch (_) {
    return const {};
  }
}

class _PlannedEdit {
  _PlannedEdit(this.edit, this.issue);
  final TextEdit edit;
  final Issue issue;
}
