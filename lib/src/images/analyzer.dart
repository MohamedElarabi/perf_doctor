import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../config/images.dart';
import '../model/finding.dart';
import '../report/renderer.dart';
import '../util/localized.dart';
import '../util/units.dart';

/// The standalone image analyser.
///
/// It reuses the same downscaler `size --fix` uses, so the before/after numbers
/// here are the numbers that fix would produce - one implementation, not two.
Report imagesReport(String root, {int maxSide = 2048, int jpegQuality = 85}) {
  final notes = <Loc>[];
  final findings = <Finding>[];
  final files = _imageFiles(root);
  final rows = <_ImageRow>[];
  var decodedTotal = 0;
  final byHash = <String, List<String>>{};

  for (final file in files) {
    final bytes = file.readAsBytesSync();
    final rel = p.relative(file.path, from: root).replaceAll(r'\', '/');
    final hash = sha256.convert(bytes).toString();
    (byHash[hash] ??= []).add(rel);
    img.Image? decoded;
    try {
      decoded = img.decodeImage(bytes);
    } catch (_) {
      notes.add(Loc('$rel could not be decoded.', '$rel ما اتعرفش يتحلل.'));
      continue;
    }
    if (decoded == null) continue;
    final pixels = decoded.width * decoded.height;
    decodedTotal += pixels * 4;
    rows.add(_ImageRow(
      path: rel,
      bytes: bytes.length,
      width: decoded.width,
      height: decoded.height,
    ));
  }

  // Oversized: bigger than the decode cap the tool recommends.
  for (final row in rows.where((r) => r.longest > maxSide)) {
    findings.add(Finding(
      id: 'IMG001',
      type: 'size',
      severity: 'medium',
      confidence: Confidence.proven,
      location: Location(file: row.path, line: 1),
      recommendation: Loc(
          'Downscale to $maxSide px on the longest side. `perf_doctor size --fix . --write` '
              'does it and prints the measured saving.',
          'صغّرها لـ$maxSide بكسل على أطول ضلع. `perf_doctor size --fix . --write` بيعملها '
              'وبيطبع المكسب المقاس.'),
      evidence: {
        'title':
            Loc('Image larger than any screen needs', 'صورة أكبر من أي شاشة'),
        'detail': Loc('${row.width}x${row.height}, ${humanBytes(row.bytes)}',
            '${row.width}x${row.height}، ${humanBytes(row.bytes)}'),
      },
      fixAvailable: true,
    ));
  }

  // Format wins: a photo saved as PNG.
  for (final row in rows) {
    if (!row.path.toLowerCase().endsWith('.png')) continue;
    if (row.bytes < 200 * 1000) continue;
    findings.add(Finding(
      id: 'IMG002',
      type: 'size',
      severity: 'low',
      confidence: Confidence.likely,
      location: Location(file: row.path, line: 1),
      recommendation: const Loc(
          'A large PNG is usually a photo. Re-exporting it as JPEG or WebP cuts the bytes; '
              'the tool does not convert formats for you, because the asset name would change.',
          'PNG كبير غالباً صورة فوتوغرافية. تصديرها JPEG أو WebP بيقلل الحجم؛ الأداة مش '
              'بتحوّل الصيغة لوحدها عشان اسم الأصل هيتغير.'),
      evidence: {
        'title':
            Loc('PNG holding photographic content', 'PNG شايل محتوى فوتوغرافي'),
        'detail': Loc('${humanBytes(row.bytes)} for ${row.width}x${row.height}',
            '${humanBytes(row.bytes)} لـ${row.width}x${row.height}'),
      },
    ));
  }

  // Duplicates by content hash.
  for (final entry in byHash.entries) {
    if (entry.value.length < 2) continue;
    findings.add(Finding(
      id: 'IMG003',
      type: 'size',
      severity: 'low',
      confidence: Confidence.proven,
      location: Location(file: entry.value.first, line: 1),
      recommendation: const Loc(
          'Keep one copy and point both references at it.',
          'خلي نسخة واحدة وخلّي الاتنين يشاوروا عليها.'),
      evidence: {
        'title':
            Loc('Identical files stored twice', 'ملفات متطابقة متخزنة مرتين'),
        'detail': Loc(entry.value.join(', '), entry.value.join(', ')),
      },
    ));
  }

  // Cache pressure: decoded bytes against Flutter's default cache sizes.
  const cacheBudget = 100 * 1000 * 1000;
  if (decodedTotal > cacheBudget ~/ 2) {
    findings.add(Finding(
      id: 'IMG004',
      type: 'memory',
      severity: decodedTotal > cacheBudget ? 'high' : 'medium',
      confidence: Confidence.likely,
      recommendation: const Loc(
          'Set cacheWidth/cacheHeight on the images a screen shows small, so the cache holds '
              'decoded copies at display size instead of full size.',
          'حدّد cacheWidth/cacheHeight للصور اللي بتتعرض صغيرة، عشان الكاش يحتفظ بنسخ '
              'بحجم العرض مش بالحجم الكامل.'),
      evidence: {
        'title':
            Loc('Decoded image weight is large', 'وزن الصور بعد فك الضغط كبير'),
        'detail': Loc(
            '${humanBytes(decodedTotal)} if every asset were decoded at once, against a '
                'default 100 MB image cache',
            '${humanBytes(decodedTotal)} لو كل الأصول اتفك ضغطها مرة واحدة، مقابل كاش صور '
                'افتراضي 100 ميجا'),
      },
    ));
  }

  // What the fix would actually produce, measured.
  final plan = downscaleImages(root,
      maxSide: maxSide, jpegQuality: jpegQuality, dryRun: true);
  final preview = StringBuffer();
  if (plan.resizes.isNotEmpty) {
    preview.writeln('| File | Before | After | Saved |');
    preview.writeln('|---|---|---|---|');
    for (final r in plan.resizes) {
      preview.writeln(
          '| `${r.path}` | ${humanBytes(r.beforeBytes)} | ${humanBytes(r.afterBytes)} | '
          '${humanBytes(r.savedBytes)} |');
    }
  }

  return Report(
    command: 'images',
    titleEn: 'Image analysis',
    titleAr: 'تحليل الصور',
    root: root,
    summary: [
      Loc('Images found: ${rows.length}', 'الصور: ${rows.length}'),
      Loc('On disk: ${humanBytes(rows.fold<int>(0, (s, r) => s + r.bytes))}',
          'على القرص: ${humanBytes(rows.fold<int>(0, (s, r) => s + r.bytes))}'),
      Loc('Decoded at once: ${humanBytes(decodedTotal)}',
          'لو اتفكوا مرة واحدة: ${humanBytes(decodedTotal)}'),
      Loc(
          'The fix would save ${humanBytes(plan.savedBytes)} across ${plan.resizes.length} file(s), '
              'measured by re-encoding in memory.',
          'الإصلاح هيوفّر ${humanBytes(plan.savedBytes)} في ${plan.resizes.length} ملف، '
              'مقاس بإعادة الترميز في الذاكرة.'),
    ],
    findings: findings,
    sections: [
      ReportSection(
        titleEn: 'Before and after',
        titleAr: 'قبل وبعد',
        bodyEn: plan.resizes.isEmpty
            ? 'Nothing would get smaller.\n'
            : preview.toString(),
        bodyAr:
            plan.resizes.isEmpty ? 'مفيش حاجة هتصغر.\n' : preview.toString(),
      ),
      ReportSection(
        titleEn: 'Every image',
        titleAr: 'كل الصور',
        bodyEn: _table(rows, arabic: false),
        bodyAr: _table(rows, arabic: true),
      ),
    ],
    notes: notes,
    facts: {
      'images': rows.length,
      'decodedBytes': decodedTotal,
      'projectedSavingBytes': plan.savedBytes,
    },
  );
}

class _ImageRow {
  _ImageRow({
    required this.path,
    required this.bytes,
    required this.width,
    required this.height,
  });

  final String path;
  final int bytes;
  final int width;
  final int height;

  int get longest => width > height ? width : height;
}

List<File> _imageFiles(String root) {
  final out = <File>[];
  for (final dirName in ['assets', 'images', 'lib']) {
    final dir = Directory(p.join(root, dirName));
    if (!dir.existsSync()) continue;
    for (final e in dir.listSync(recursive: true)) {
      if (e is! File) continue;
      final lower = e.path.toLowerCase();
      if (lower.endsWith('.png') ||
          lower.endsWith('.jpg') ||
          lower.endsWith('.jpeg') ||
          lower.endsWith('.gif') ||
          lower.endsWith('.webp')) {
        out.add(e);
      }
    }
  }
  return out;
}

String _table(List<_ImageRow> rows, {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(
      arabic ? '| الملف | الحجم | الأبعاد |' : '| File | Size | Dimensions |');
  b.writeln('|---|---|---|');
  for (final r in rows) {
    b.writeln(
        '| `${r.path}` | ${humanBytes(r.bytes)} | ${r.width}x${r.height} |');
  }
  return b.toString();
}
