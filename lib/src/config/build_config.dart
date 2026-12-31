import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../fixes/apply.dart';
import '../model/issue.dart';
import '../util/localized.dart';
import '../model/rules.dart';

/// Release-build settings and dead assets: what the tool can change in a
/// project's configuration, as opposed to its Dart code.
class ConfigResult {
  ConfigResult({
    required this.issues,
    required this.changes,
    required this.notes,
  });

  final List<Issue> issues;
  final List<FileChange> changes;
  final List<Loc> notes;
}

/// How far config is allowed to go with "nothing references this".
///
/// A code search cannot see a path built at runtime, a name in generated code, a
/// value in a JSON config or a remote flag. So the default is to report and keep;
/// removing files needs an explicit decision, either the allowlist file or
/// [allowDelete] from `--force`.
class ConfigOptions {
  const ConfigOptions({this.allowDelete = false, this.allowlist = const {}});

  final bool allowDelete;
  final Set<String> allowlist;

  bool mayRemove(String path) => allowDelete || allowlist.contains(path);
}

ConfigResult analyzeConfig(String root,
    {ConfigOptions options = const ConfigOptions()}) {
  final issues = <Issue>[];
  final changes = <FileChange>[];
  final notes = <Loc>[];

  _gradle(root, issues, changes, notes);
  _xcode(root, issues, notes);
  final literals = _dartStringLiterals(root, notes);
  _pubspec(root, literals, issues, changes, notes, options);
  _releaseScript(root, changes, notes);

  return ConfigResult(issues: issues, changes: changes, notes: notes);
}

// --- Android release settings ----------------------------------------------

void _gradle(String root, List<Issue> issues, List<FileChange> changes,
    List<Loc> notes) {
  final candidates = [
    p.join(root, 'android', 'app', 'build.gradle'),
    p.join(root, 'android', 'app', 'build.gradle.kts'),
  ];
  String? path;
  for (final c in candidates) {
    if (File(c).existsSync()) {
      path = c;
      break;
    }
  }
  if (path == null) {
    notes.add(const Loc(
        'No android/app/build.gradle found, so the release settings were not checked.',
        'مفيش android/app/build.gradle، فإعدادات الـrelease ما اتفحصتش.'));
    return;
  }
  final rel = p.relative(path, from: root).replaceAll(r'\', '/');
  final source = File(path).readAsStringSync();
  final isKotlin = path.endsWith('.kts');

  final releaseIndex = source.indexOf(RegExp(r'buildTypes\s*\{'));
  if (releaseIndex < 0) {
    notes.add(Loc('$rel has no buildTypes block; release settings left alone.',
        '$rel مفيهوش بلوك buildTypes؛ إعدادات الـrelease ما اتلمستش.'));
    return;
  }
  final releaseMatch =
      RegExp(r'release\s*\{').firstMatch(source.substring(releaseIndex));
  if (releaseMatch == null) {
    notes.add(Loc('$rel has no release buildType; release settings left alone.',
        '$rel مفيهوش buildType اسمه release؛ إعدادات الـrelease ما اتلمستش.'));
    return;
  }
  final releaseKeyword = releaseIndex + releaseMatch.start;
  final releaseStart = releaseIndex + releaseMatch.end;
  final releaseEnd = _matchingBrace(source, releaseStart - 1);
  if (releaseEnd < 0) {
    notes.add(Loc(
        '$rel: could not read the release block; release settings left alone.',
        '$rel: مقدرتش أقرأ بلوك الـrelease؛ إعدادات الـrelease ما اتلمستش.'));
    return;
  }
  final block = source.substring(releaseStart, releaseEnd);

  final hasMinify = RegExp(r'minifyEnabled|isMinifyEnabled').hasMatch(block);
  final hasShrink =
      RegExp(r'shrinkResources|isShrinkResources').hasMatch(block);
  if (hasMinify && hasShrink) return;

  final indent = '${_indentOf(source, releaseKeyword)}    ';
  final added = <String>[];
  if (!hasMinify) {
    added.add(isKotlin
        ? '${indent}isMinifyEnabled = true'
        : '${indent}minifyEnabled true');
  }
  if (!hasShrink) {
    added.add(isKotlin
        ? '${indent}isShrinkResources = true'
        : '${indent}shrinkResources true');
  }
  final after =
      source.replaceRange(releaseStart, releaseStart, '\n${added.join('\n')}');
  changes.add(FileChange(
    path: rel,
    before: source,
    after: after,
    rules: const ['BUILD001'],
    summariesEn: [
      'Enabled ${added.map((a) => a.trim()).join(' and ')} in the release buildType'
    ],
    summariesAr: [
      'اتشغّل ${added.map((a) => a.trim()).join(' و')} في buildType اسمه release'
    ],
  ));
  issues.add(Issue(
    rule: Rules.build001,
    file: rel,
    line: _lineOf(source, releaseStart),
    column: 1,
    snippet: 'release { ... }',
    detailEn: hasMinify
        ? 'shrinkResources is missing'
        : 'minifyEnabled and shrinkResources are missing',
    detailAr: hasMinify
        ? 'shrinkResources ناقص'
        : 'minifyEnabled و shrinkResources ناقصين',
  ));
}

int _matchingBrace(String source, int openIndex) {
  var depth = 0;
  for (var i = openIndex; i < source.length; i++) {
    final ch = source[i];
    if (ch == '{') depth++;
    if (ch == '}') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

String _indentOf(String source, int offset) {
  final start = source.lastIndexOf('\n', offset > 0 ? offset - 1 : 0) + 1;
  var i = start;
  while (i < source.length && (source[i] == ' ' || source[i] == '\t')) {
    i++;
  }
  return source.substring(start, i);
}

int _lineOf(String source, int offset) =>
    '\n'.allMatches(source.substring(0, offset)).length + 1;

// --- iOS release settings ---------------------------------------------------

void _xcode(String root, List<Issue> issues, List<Loc> notes) {
  final project =
      File(p.join(root, 'ios', 'Runner.xcodeproj', 'project.pbxproj'));
  if (!project.existsSync()) {
    notes.add(const Loc(
        'No ios/Runner.xcodeproj found, so the iOS release settings were not checked.',
        'مفيش ios/Runner.xcodeproj، فإعدادات release للـiOS ما اتفحصتش.'));
    return;
  }
  final source = project.readAsStringSync();
  final releaseBlocks = RegExp(r'buildSettings\s*=\s*\{').allMatches(source);
  if (releaseBlocks.isEmpty) {
    notes.add(const Loc(
        'ios/Runner.xcodeproj has no buildSettings blocks; left alone.',
        'ios/Runner.xcodeproj مفيهوش بلوكات buildSettings؛ ما اتلمسش.'));
    return;
  }
  var checked = 0;
  var missing = 0;
  var firstLine = 0;
  for (final match in releaseBlocks) {
    final open = match.end - 1;
    final close = _matchingBrace(source, open);
    if (close < 0) continue;
    final block = source.substring(open, close);
    // Only configurations named Release matter here.
    final tail = source.substring(close, (close + 120).clamp(0, source.length));
    if (!tail.contains('name = Release;')) continue;
    checked++;
    if (!block.contains('DEPLOYMENT_POSTPROCESSING') ||
        !block.contains('STRIP_INSTALLED_PRODUCT')) {
      missing++;
      if (firstLine == 0) firstLine = _lineOf(source, open);
    }
  }
  if (checked == 0) {
    notes.add(const Loc(
        'No Release configuration was found in project.pbxproj; iOS settings left alone.',
        'مفيش configuration اسمها Release في project.pbxproj؛ إعدادات iOS ما اتلمستش.'));
    return;
  }
  if (missing == 0) return;
  issues.add(Issue(
    rule: Rules.build006,
    file: 'ios/Runner.xcodeproj/project.pbxproj',
    line: firstLine,
    column: 1,
    snippet: 'buildSettings = { ... } // Release',
    detailEn: '$missing of $checked Release configuration(s) do not set '
        'DEPLOYMENT_POSTPROCESSING / STRIP_INSTALLED_PRODUCT',
    detailAr: '$missing من $checked إعداد Release مش بتحط '
        'DEPLOYMENT_POSTPROCESSING / STRIP_INSTALLED_PRODUCT',
  ));
}

// --- pubspec assets and fonts ----------------------------------------------

Set<String> _dartStringLiterals(String root, List<Loc> notes) {
  final out = <String>{};
  final libDir = Directory(p.join(root, 'lib'));
  if (!libDir.existsSync()) return out;
  for (final entity in libDir.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    final source = entity.readAsStringSync();
    for (final m in RegExp(r"'([^'\n]*)'").allMatches(source)) {
      out.add(m.group(1)!);
    }
    for (final m in RegExp('"([^"\n]*)"').allMatches(source)) {
      out.add(m.group(1)!);
    }
  }
  return out;
}

bool _referenced(Set<String> literals, String path) {
  final name = p.basename(path);
  for (final literal in literals) {
    if (literal == path || literal.endsWith('/$name') || literal == name) {
      return true;
    }
    if (literal.contains(name)) return true;
  }
  return false;
}

void _pubspec(
  String root,
  Set<String> literals,
  List<Issue> issues,
  List<FileChange> changes,
  List<Loc> notes,
  ConfigOptions options,
) {
  final pubspec = File(p.join(root, 'pubspec.yaml'));
  if (!pubspec.existsSync()) return;
  final source = pubspec.readAsStringSync();
  final lines = source.split('\n');
  Object? doc;
  try {
    doc = loadYaml(source);
  } catch (e) {
    notes.add(Loc(
        'pubspec.yaml did not parse ($e); assets and fonts left alone.',
        'pubspec.yaml ما اتحللش ($e)؛ الأصول والخطوط ما اتلمستش.'));
    return;
  }
  final flutter = doc is Map ? doc['flutter'] : null;
  if (flutter is! Map) return;

  final deleteLines = <int>{};
  final moves = <FileMove>[];
  final keptUnreferenced = <String>[];

  // Fonts: a declared family that no Dart literal mentions.
  final fonts = flutter['fonts'];
  if (fonts is List) {
    for (final family in fonts) {
      if (family is! Map) continue;
      final name = family['family']?.toString();
      if (name == null) continue;
      if (literals.any((l) => l.contains(name))) continue;
      final start =
          _findLine(lines, RegExp('^\\s*-\\s*family:\\s*$name\\s*\$'));
      if (start < 0) continue;
      var end = start + 1;
      final indent = _leadingSpaces(lines[start]);
      while (end < lines.length) {
        if (lines[end].trim().isEmpty) {
          end++;
          continue;
        }
        if (_leadingSpaces(lines[end]) <= indent &&
            lines[end].trim().startsWith('- ')) {
          break;
        }
        if (_leadingSpaces(lines[end]) < indent) break;
        end++;
      }
      final fontAssets = <String>[];
      for (var i = start; i < end; i++) {
        final asset = RegExp(r'asset:\s*(\S+)').firstMatch(lines[i]);
        if (asset != null) fontAssets.add(asset.group(1)!);
      }
      final allowed = fontAssets.isEmpty || fontAssets.any(options.mayRemove);
      if (allowed) {
        for (var i = start; i < end; i++) {
          deleteLines.add(i);
        }
        for (final path in fontAssets) {
          if (File(p.join(root, path)).existsSync()) {
            moves.add(FileMove(path, '.perf_doctor/removed/$path'));
          }
        }
      } else {
        keptUnreferenced.add('font family $name');
      }
      issues.add(Issue(
        rule: Rules.build002,
        file: 'pubspec.yaml',
        line: start + 1,
        column: 1,
        snippet: 'family: $name',
        detailEn: 'No Dart code mentions "$name"',
        detailAr: 'مفيش كود Dart بيذكر "$name"',
      ));
    }
  }

  // Assets: a single-file entry nothing references.
  final assets = flutter['assets'];
  if (assets is List) {
    for (final asset in assets) {
      final path = asset?.toString();
      if (path == null) continue;
      final line =
          _findLine(lines, RegExp('^\\s*-\\s*${RegExp.escape(path)}\\s*\$'));
      if (line < 0) continue;
      final isDirectory = Directory(p.join(root, path)).existsSync();
      if (isDirectory) {
        final files = Directory(p.join(root, path))
            .listSync(recursive: true)
            .whereType<File>()
            .map((f) => p.relative(f.path, from: root).replaceAll(r'\', '/'))
            .toList();
        final unreferenced =
            files.where((f) => !_referenced(literals, f)).toList();
        if (unreferenced.isNotEmpty) {
          issues.add(Issue(
            rule: Rules.build004,
            file: 'pubspec.yaml',
            line: line + 1,
            column: 1,
            snippet: '- $path',
            detailEn:
                '${unreferenced.length} of ${files.length} files in this directory are never '
                'named in code (${unreferenced.take(3).join(', ')})',
            detailAr:
                '${unreferenced.length} من ${files.length} ملف في المجلد ده مش مذكورين في الكود',
          ));
        }
        continue;
      }
      if (_referenced(literals, path)) continue;
      if (options.mayRemove(path)) {
        deleteLines.add(line);
        if (File(p.join(root, path)).existsSync()) {
          moves.add(FileMove(path, '.perf_doctor/removed/$path'));
        }
      } else {
        keptUnreferenced.add(path);
      }
      issues.add(Issue(
        rule: Rules.build003,
        file: 'pubspec.yaml',
        line: line + 1,
        column: 1,
        snippet: '- $path',
        detailEn: 'Nothing in lib/ names this file',
        detailAr: 'مفيش حاجة في lib/ بتذكر الملف ده',
      ));
    }
  }

  // A `fonts:` key with no families left is noise, and an empty one is not
  // valid for Flutter's tooling either.
  if (deleteLines.isNotEmpty) {
    final fontsLine = _findLine(lines, RegExp(r'^\s*fonts:\s*$'));
    if (fontsLine >= 0) {
      var stillUsed = false;
      for (var i = fontsLine + 1; i < lines.length; i++) {
        if (lines[i].trim().isEmpty) continue;
        if (_leadingSpaces(lines[i]) <= _leadingSpaces(lines[fontsLine])) break;
        if (deleteLines.contains(i)) continue;
        stillUsed = true;
        break;
      }
      if (!stillUsed) deleteLines.add(fontsLine);
    }
  }

  if (keptUnreferenced.isNotEmpty) {
    notes.add(Loc(
        '${keptUnreferenced.length} unreferenced asset(s) kept: a code search cannot see a path '
            'built at runtime, generated code, a JSON config or a remote flag. Add a path to '
            '.perf_doctor/allow-delete, or run with --force, to remove them.',
        '${keptUnreferenced.length} أصل مش مستخدم اتحفظ: البحث في الكود مش شايف المسارات '
            'المبنية وقت التشغيل ولا الكود المولّد ولا ملفات JSON ولا الإعدادات البعيدة. ضيف المسار '
            'في .perf_doctor/allow-delete أو شغّل --force لو عايز تشيلهم.'));
  }
  if (deleteLines.isEmpty) return;
  final kept = <String>[];
  for (var i = 0; i < lines.length; i++) {
    if (!deleteLines.contains(i)) kept.add(lines[i]);
  }
  changes.add(FileChange(
    path: 'pubspec.yaml',
    before: source,
    after: kept.join('\n'),
    rules: ['BUILD002', 'BUILD003'],
    summariesEn: [
      'Removed ${deleteLines.length} unused line(s) from pubspec.yaml'
    ],
    summariesAr: ['اتشال ${deleteLines.length} سطر مش مستخدم من pubspec.yaml'],
  ));
  if (moves.isNotEmpty) {
    notes.add(Loc(
        '${moves.length} file(s) will be moved to .perf_doctor/removed/ instead of deleted.',
        '${moves.length} ملف هيتنقل لـ.perf_doctor/removed/ بدل ما يتمسح.'));
  }
}

int _leadingSpaces(String line) {
  var i = 0;
  while (i < line.length && line[i] == ' ') {
    i++;
  }
  return i;
}

int _findLine(List<String> lines, RegExp pattern) {
  for (var i = 0; i < lines.length; i++) {
    if (pattern.hasMatch(lines[i])) return i;
  }
  return -1;
}

// --- release build script --------------------------------------------------

void _releaseScript(String root, List<FileChange> changes, List<Loc> notes) {
  final path = p.join(root, 'scripts', 'build_release.sh');
  if (File(path).existsSync()) return;
  final script = '''#!/usr/bin/env bash
# Generated by perf_doctor: a release build with the size and symbol settings
# that Flutter recommends, in one place so it is not retyped per project.
set -euo pipefail
cd "\$(dirname "\$0")/.."
flutter build appbundle --release \\
  --obfuscate \\
  --split-debug-info=build/symbols \\
  --tree-shake-icons
# iOS uses the same flags; the Xcode side also needs
# DEPLOYMENT_POSTPROCESSING = YES and STRIP_INSTALLED_PRODUCT = YES.
# flutter build ipa --release --obfuscate --split-debug-info=build/symbols
echo "Symbols are in build/symbols - keep them, they are what makes a stack trace readable."
''';
  changes.add(FileChange(
    path: 'scripts/build_release.sh',
    before: '',
    after: script,
    rules: const ['BUILD001'],
    summariesEn: [
      'Added scripts/build_release.sh: obfuscate, split debug info, tree-shake icons'
    ],
    summariesAr: [
      'اتضاف scripts/build_release.sh: تشويش الأسماء وفصل معلومات التصحيح وتشذيب الأيقونات'
    ],
  ));
}

/// Writes the config changes with the same backup layout the source fixer uses,
/// so `perf_doctor undo` restores both.
String applyConfigChanges(String root, List<FileChange> changes) {
  final stamp = DateTime.now()
      .toIso8601String()
      .replaceAll(RegExp(r'[:.]'), '-')
      .substring(0, 19);
  final backupDir = p.join(root, '.perf_doctor', 'backup-$stamp');
  Directory(backupDir).createSync(recursive: true);
  for (final c in changes) {
    final target = File(p.join(backupDir, 'files', c.path));
    target.parent.createSync(recursive: true);
    target.writeAsStringSync(c.before);
    final live = File(p.join(root, c.path));
    live.parent.createSync(recursive: true);
    live.writeAsStringSync(c.after);
  }
  File(p.join(backupDir, 'manifest.json'))
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
    'createdAt': DateTime.now().toIso8601String(),
    'root': root,
    'kind': 'config',
    'files': changes.map((c) => {'path': c.path, 'rules': c.rules}).toList(),
  }));
  return backupDir;
}

/// Config findings and changes, in the same two languages as the rest.
String renderConfigReport(String root, ConfigResult result,
    {required bool arabic}) {
  final b = StringBuffer();
  if (arabic) {
    b.writeln('# إعدادات البناء');
    b.writeln();
    b.writeln('- المشروع: `$root`');
    b.writeln(
        '- مشاكل: ${result.issues.length} · تعديلات جاهزة: ${result.changes.length}');
    b.writeln();
    for (final i in result.issues) {
      b.writeln(
          '### `${i.file}:${i.line}` · **${i.rule.code}** · ${i.rule.titleAr}');
      b.writeln();
      b.writeln('- التفاصيل: ${i.detailAr ?? ''}');
      b.writeln('- الإصلاح: ${i.rule.fixAr}');
      b.writeln();
    }
    for (final c in result.changes) {
      b.writeln('### `${c.path}`');
      b.writeln();
      for (final s in c.summariesAr) {
        b.writeln('- $s');
      }
      b.writeln();
      b.writeln('```diff');
      b.writeln(c.diff);
      b.writeln('```');
      b.writeln();
    }
  } else {
    b.writeln('# Build configuration');
    b.writeln();
    b.writeln('- Project: `$root`');
    b.writeln(
        '- Issues: ${result.issues.length} · ready changes: ${result.changes.length}');
    b.writeln();
    for (final i in result.issues) {
      b.writeln(
          '### `${i.file}:${i.line}` · **${i.rule.code}** · ${i.rule.titleEn}');
      b.writeln();
      b.writeln('- Detail: ${i.detailEn ?? ''}');
      b.writeln('- Fix: ${i.rule.fixEn}');
      b.writeln();
    }
    for (final c in result.changes) {
      b.writeln('### `${c.path}`');
      b.writeln();
      for (final s in c.summariesEn) {
        b.writeln('- $s');
      }
      b.writeln();
      b.writeln('```diff');
      b.writeln(c.diff);
      b.writeln('```');
      b.writeln();
    }
  }
  if (result.notes.isNotEmpty) {
    b.writeln(arabic ? '## ملاحظات' : '## Notes');
    b.writeln();
    for (final n in result.notes) {
      b.writeln('- ${arabic ? n.ar : n.en}');
    }
    b.writeln();
  }
  return b.toString();
}
