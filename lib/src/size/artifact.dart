import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import '../model/finding.dart';
import '../report/renderer.dart';
import '../util/localized.dart';
import '../util/units.dart';
import 'commands.dart';

/// One file inside the built artifact.
class SizeEntry {
  SizeEntry(this.path, this.bytes, this.category);

  final String path;

  /// Uncompressed size in bytes.
  final int bytes;
  final String category;
}

/// One reason the artifact is as big as it is, with what it costs and what
/// removing it would save.
///
/// [savingBytes] is only set when the number follows from the artifact itself
/// (duplicated libraries, a debug kernel, x86 code). When it would need a rebuild
/// or a re-encode that has not happened yet, it stays null and the report says so
/// instead of inventing a number.
class SizeCause {
  SizeCause({
    required this.code,
    required this.titleEn,
    required this.titleAr,
    required this.atStakeBytes,
    required this.savingBytes,
    required this.actionEn,
    required this.actionAr,
    this.detailEn = '',
    this.detailAr = '',
  });

  final String code;
  final String titleEn;
  final String titleAr;
  final int atStakeBytes;
  final int? savingBytes;
  final String actionEn;
  final String actionAr;
  final String detailEn;
  final String detailAr;

  /// Ranking weight: what is known to be saveable first, then what is at stake.
  int get weight => savingBytes ?? (atStakeBytes ~/ 2);
}

class SizeReport {
  SizeReport({
    required this.path,
    required this.totalBytes,
    required this.isBundle,
    required this.entries,
    required this.byCategory,
    required this.causes,
    required this.findings,
    required this.notes,
  });

  final String path;
  final int totalBytes;
  final bool isBundle;
  final List<SizeEntry> entries;
  final Map<String, int> byCategory;

  /// Ordered by impact: biggest known saving first.
  final List<SizeCause> causes;

  /// What the numbers mean for this build, in plain sentences, in both languages.
  final List<Loc> findings;
  final List<String> notes;

  /// Sum of the uncompressed entry sizes. The file on disk is smaller, because
  /// an APK is a zip; shares are computed against this so they add up to 100%.
  int get contentBytes => entries.fold<int>(0, (sum, e) => sum + e.bytes);

  /// Everything the report can prove is removable without changing the app.
  ///
  /// x86 code is not counted separately when the ABI-duplication cause is
  /// present: dropping to one ABI already removes it, and adding both would
  /// claim the same bytes twice.
  int get knownSaving {
    final hasAbiDup = causes.any((c) => c.code == 'ABI001');
    return causes.fold<int>(0, (sum, c) {
      if (c.savingBytes == null) return sum;
      if (hasAbiDup && c.code == 'ABI002') return sum;
      return sum + c.savingBytes!;
    });
  }

  List<SizeEntry> top([int n = 15]) {
    final sorted = [...entries]..sort((a, b) => b.bytes.compareTo(a.bytes));
    return sorted.take(n).toList();
  }
}

/// Arabic label for a category key. Machine key stays the same in JSON; this is
/// only the name a person reads.
String categoryLabelAr(String key) =>
    const {
      'native libs': 'مكتبات أصلية',
      'code (dex)': 'كود (dex)',
      'app assets': 'أصول التطبيق',
      'app fonts': 'خطوط التطبيق',
      'flutter runtime assets': 'أصول Flutter',
      'other assets': 'أصول أخرى',
      'android resources': 'موارد أندرويد',
      'manifest + resource table': 'المانيفست وجدول الموارد',
      'signature': 'التوقيع',
      'other': 'أخرى',
    }[key] ??
    key;

String _category(String path, bool bundle, {bool ios = false}) {
  var p0 = path;
  if (bundle && p0.startsWith('base/')) p0 = p0.substring(5);
  if (ios) return _categoryIos(p0);
  if (p0.startsWith('lib/')) return 'native libs';
  if (p0.startsWith('classes') && p0.endsWith('.dex')) return 'code (dex)';
  if (p0.startsWith('assets/flutter_assets/assets/')) return 'app assets';
  if (p0.startsWith('assets/flutter_assets/fonts/')) return 'app fonts';
  if (p0.startsWith('assets/flutter_assets/')) return 'flutter runtime assets';
  if (p0.startsWith('assets/')) return 'other assets';
  if (p0.startsWith('res/')) return 'android resources';
  if (p0 == 'AndroidManifest.xml' || p0 == 'resources.arsc') {
    return 'manifest + resource table';
  }
  if (p0.startsWith('META-INF/')) return 'signature';
  return 'other';
}

/// An .ipa is a zip with `Payload/<App>.app/` inside. The same breakdown
/// applies: the app binary is the code, Frameworks are the native libraries,
/// Assets.car and the resource bundles are resources, and fonts sit in the app.
String _categoryIos(String path) {
  final lower = path.toLowerCase();
  if (lower.contains('.app/frameworks/') || lower.contains('.framework/')) {
    return 'frameworks';
  }
  if (RegExp(r'\.app/[^/]+\.app/').hasMatch(path) && !lower.endsWith('.png')) {
    return 'other';
  }
  final appBinary = RegExp(r'^Payload/[^/]+\.app/([^/]+)$').firstMatch(path);
  if (appBinary != null && !appBinary.group(1)!.contains('.')) {
    return 'app binary';
  }
  if (lower.endsWith('.ttf') ||
      lower.endsWith('.otf') ||
      lower.contains('/fonts/')) {
    return 'app fonts';
  }
  if (lower.endsWith('assets.car') || lower.endsWith('.car')) {
    return 'assets (Assets.car)';
  }
  if (lower.endsWith('.png') ||
      lower.endsWith('.jpg') ||
      lower.endsWith('.jpeg') ||
      lower.endsWith('.gif') ||
      lower.endsWith('.pdf')) {
    return 'app assets';
  }
  if (lower.endsWith('.nib') ||
      lower.endsWith('.storyboardc') ||
      lower.contains('.storyboardc/')) {
    return 'resources';
  }
  if (lower.contains('/plugins/') || lower.contains('.bundle/')) {
    return 'resources';
  }
  if (lower.endsWith('.dylib') || lower.endsWith('.so')) return 'frameworks';
  return 'other';
}

/// Reads an APK or an AAB and breaks it down. Nothing is executed: this reads
/// the zip entries and their sizes.
SizeReport analyzeArtifact(String artifactPath) {
  final file = File(artifactPath);
  if (!file.existsSync()) {
    throw ArgumentError('No such file: $artifactPath');
  }
  final notes = <String>[];
  final bytes = file.readAsBytesSync();
  final archive = ZipDecoder().decodeBytes(bytes, verify: false);
  final isBundle = artifactPath.endsWith('.aab');
  final isIpa = artifactPath.endsWith('.ipa');
  final entries = <SizeEntry>[];
  for (final entry in archive.files) {
    if (!entry.isFile) continue;
    entries.add(SizeEntry(
      entry.name,
      entry.size,
      _category(entry.name, isBundle, ios: isIpa),
    ));
  }
  final total = bytes.length;
  final byCategory = <String, int>{};
  for (final e in entries) {
    byCategory[e.category] = (byCategory[e.category] ?? 0) + e.bytes;
  }
  final report = SizeReport(
    path: artifactPath,
    totalBytes: total,
    isBundle: isBundle,
    entries: entries,
    byCategory: byCategory,
    causes: const [],
    findings: [],
    notes: notes,
  );
  final causes = _causes(report);
  final ranked = SizeReport(
    path: report.path,
    totalBytes: report.totalBytes,
    isBundle: report.isBundle,
    entries: report.entries,
    byCategory: report.byCategory,
    causes: causes,
    findings: [for (final c in causes) Loc(c.titleEn, c.titleAr)],
    notes: notes,
  );
  return ranked;
}

/// Where the weight actually is, ordered by what removing it would save.
///
/// The point of this list is that a 500 KB image can never lead it while tens of
/// megabytes of the same library are shipped three times.
List<SizeCause> _causes(SizeReport report) {
  final causes = <SizeCause>[];
  final entries = report.entries;

  // --- native libraries, per ABI -------------------------------------------------
  final libs = <String, Map<String, int>>{}; // basename -> abi -> bytes
  final abiTotals = <String, int>{};
  for (final e in entries) {
    final m = RegExp(r'(?:^|/)lib/([^/]+)/(.+)$').firstMatch(e.path);
    if (m == null) continue;
    final abi = m.group(1)!;
    final name = m.group(2)!;
    abiTotals[abi] = (abiTotals[abi] ?? 0) + e.bytes;
    (libs[name] ??= {})[abi] = (libs[name] ?? const {})[abi] ?? 0;
    libs[name]![abi] = e.bytes;
  }

  var duplicateAtStake = 0;
  var duplicateSaving = 0;
  final duplicated = <String>[];
  for (final entry in libs.entries) {
    final perAbi = entry.value;
    if (perAbi.length < 2) continue;
    final total = perAbi.values.fold<int>(0, (a, b) => a + b);
    final largest = perAbi.values.reduce((a, b) => a > b ? a : b);
    duplicateAtStake += total;
    duplicateSaving += total - largest;
    duplicated
        .add('${entry.key} (${perAbi.length} copies, ${humanBytes(total)})');
  }
  if (duplicateSaving > 0) {
    duplicated.sort((a, b) => b.length.compareTo(a.length));
    final abiList = abiTotals.entries
        .map((e) => '${e.key} ${humanBytes(e.value)}')
        .join(', ');
    causes.add(SizeCause(
      code: 'ABI001',
      titleEn:
          'The same native libraries are shipped in ${abiTotals.length} ABIs',
      titleAr: 'نفس المكتبات الأصلية متكررة في ${abiTotals.length} معماريات',
      atStakeBytes: duplicateAtStake,
      savingBytes: duplicateSaving,
      actionEn: 'dart run perf_doctor size --fix . --build --artifact this.apk',
      actionAr: 'dart run perf_doctor size --fix . --build --artifact this.apk',
      detailEn:
          'Per ABI: $abiList. Duplicated: ${duplicated.take(4).join('; ')}.',
      detailAr:
          'لكل معمارية: $abiList. المكرر: ${duplicated.take(4).join('; ')}.',
    ));
  }

  // x86 code that only emulators need.
  final x86 = entries
      .where((e) => RegExp(r'(?:^|/)lib/(x86|x86_64)/').hasMatch(e.path))
      .fold<int>(0, (sum, e) => sum + e.bytes);
  if (x86 > 0) {
    causes.add(SizeCause(
      code: 'ABI002',
      titleEn: 'x86 libraries are in the build',
      titleAr: 'مكتبات x86 موجودة في البناء',
      atStakeBytes: x86,
      savingBytes: x86,
      actionEn:
          'dart run perf_doctor size --fix . --build --target-platform android-arm64,android-arm',
      actionAr:
          'dart run perf_doctor size --fix . --build --target-platform android-arm64,android-arm',
      detailEn: 'Only emulators run x86; a phone never loads these bytes.',
      detailAr: 'المحاكي بس بيشغّل x86، الموبايل مش بيحمّل البايتات دي.',
    ));
  }

  // --- iOS: the app binary and the frameworks -----------------------------------
  if (report.path.toLowerCase().endsWith('.ipa')) {
    final appBinary = entries.where((e) => e.category == 'app binary').toList();
    if (appBinary.isNotEmpty) {
      final biggest = appBinary.reduce((a, b) => a.bytes > b.bytes ? a : b);
      causes.add(SizeCause(
        code: 'IOS001',
        titleEn: 'The app binary is ${humanBytes(biggest.bytes)}',
        titleAr: 'ملف التطبيق التنفيذي ${humanBytes(biggest.bytes)}',
        atStakeBytes: biggest.bytes,
        savingBytes: null,
        actionEn:
            'build with --obfuscate --split-debug-info, and strip symbols in Xcode '
            '(STRIP_INSTALLED_PRODUCT = YES)',
        actionAr: 'ابني بـ--obfuscate --split-debug-info، وشيل الرموز في Xcode '
            '(STRIP_INSTALLED_PRODUCT = YES)',
        detailEn:
            '${biggest.path}. The saving depends on the symbols and architecture slices '
            'in the build, so it is not claimed before a rebuild.',
        detailAr:
            '${biggest.path}. المكسب بيعتمد على الرموز والمعماريات في البناء، فمش بنكتبه '
            'قبل إعادة البناء.',
      ));
    }
    final frameworks = entries.where((e) => e.category == 'frameworks').toList()
      ..sort((a, b) => b.bytes.compareTo(a.bytes));
    final frameworkBytes = frameworks.fold<int>(0, (sum, e) => sum + e.bytes);
    if (frameworkBytes > 0) {
      causes.add(SizeCause(
        code: 'IOS002',
        titleEn: 'Frameworks take ${humanBytes(frameworkBytes)}',
        titleAr: 'الأطر (frameworks) واخدة ${humanBytes(frameworkBytes)}',
        atStakeBytes: frameworkBytes,
        savingBytes: null,
        actionEn:
            'check for unused pods and bitcode, and ship one architecture slice for the '
            'App Store',
        actionAr:
            'راجع الـpods غير المستخدمة والـbitcode، وانشر شريحة معمارية واحدة للـApp Store',
        detailEn:
            'Biggest: ${frameworks.take(3).map((e) => '${e.path.split('/').last} ${humanBytes(e.bytes)}').join(', ')}.',
        detailAr:
            'الأكبر: ${frameworks.take(3).map((e) => '${e.path.split('/').last} ${humanBytes(e.bytes)}').join(', ')}.',
      ));
    }
    final assetCar =
        entries.where((e) => e.category == 'assets (Assets.car)').toList();
    if (assetCar.isNotEmpty) {
      final bytes = assetCar.fold<int>(0, (sum, e) => sum + e.bytes);
      causes.add(SizeCause(
        code: 'IOS003',
        titleEn: 'Compiled assets (Assets.car) take ${humanBytes(bytes)}',
        titleAr: 'الأصول المجمّعة (Assets.car) واخدة ${humanBytes(bytes)}',
        atStakeBytes: bytes,
        savingBytes: null,
        actionEn:
            'remove unused image sets in the asset catalog; Xcode cannot see unused ones',
        actionAr:
            'شيل مجموعات الصور غير المستخدمة من كتالوج الأصول؛ Xcode مش بيشوفها',
        detailEn:
            'Assets.car is opaque once compiled, so the saving is only known after a '
            'rebuild.',
        detailAr:
            'Assets.car بيتجمّع ومش مقروء، فالمكسب بيتعرف بعد إعادة البناء.',
      ));
    }
  }

  // --- debug leftovers -----------------------------------------------------------
  final kernel = entries
      .where((e) =>
          e.path.endsWith('kernel_blob.bin') ||
          e.path.endsWith('isolate_snapshot_data'))
      .fold<int>(0, (sum, e) => sum + e.bytes);
  if (kernel > 0) {
    causes.add(SizeCause(
      code: 'BUILD007',
      titleEn: 'This is a debug build (kernel and snapshot are inside)',
      titleAr: 'ده بناء debug (الـkernel والـsnapshot جواه)',
      atStakeBytes: kernel,
      savingBytes: kernel,
      actionEn: 'flutter build apk --release',
      actionAr: 'flutter build apk --release',
      detailEn:
          'Debug builds carry the kernel for hot reload. Release builds drop it entirely.',
      detailAr:
          'بناء الـdebug شايل الـkernel عشان الـhot reload. الـrelease بيشيله خالص.',
    ));
  }

  // --- images --------------------------------------------------------------------
  final images = entries
      .where((e) =>
          RegExp(r'\.(png|jpe?g|gif)$', caseSensitive: false).hasMatch(e.path))
      .where((e) => e.path.contains('flutter_assets'))
      .toList()
    ..sort((a, b) => b.bytes.compareTo(a.bytes));
  final imageBytes = images.fold<int>(0, (sum, e) => sum + e.bytes);
  final bigImages = images.where((e) => e.bytes > 100 * 1000).toList();
  if (imageBytes > 0 && bigImages.isNotEmpty) {
    causes.add(SizeCause(
      code: 'ASSET001',
      titleEn:
          'Images: ${bigImages.length} file${bigImages.length == 1 ? '' : 's'} over 100 KB, ${humanBytes(imageBytes)} in total',
      titleAr:
          'الصور: ${bigImages.length} ملف فوق 100 كيلوبايت، ${humanBytes(imageBytes)} الإجمالي',
      atStakeBytes: imageBytes,
      savingBytes: null,
      actionEn: 'dart run perf_doctor size --fix <project> --write',
      actionAr: 'dart run perf_doctor size --fix <project> --write',
      detailEn:
          'Biggest: ${bigImages.take(3).map((e) => '${e.path.split('/').last} ${humanBytes(e.bytes)}').join(', ')}. '
          'The saving is measured by --fix when it re-encodes them, not estimated here.',
      detailAr:
          'الأكبر: ${bigImages.take(3).map((e) => '${e.path.split('/').last} ${humanBytes(e.bytes)}').join(', ')}. '
          'المكسب بيتقاس لما --fix يعيد ترميزها، مش تقدير من هنا.',
    ));
  }

  // --- fonts ---------------------------------------------------------------------
  final fonts = entries
      .where(
          (e) => RegExp(r'\.(ttf|otf)$', caseSensitive: false).hasMatch(e.path))
      .toList()
    ..sort((a, b) => b.bytes.compareTo(a.bytes));
  final fontBytes = fonts.fold<int>(0, (sum, e) => sum + e.bytes);
  if (fontBytes > 0) {
    final iconsFont = fonts
        .where((e) => e.path.toLowerCase().contains('materialicons'))
        .fold<int>(0, (s, e) => s + e.bytes);
    final appFonts = fontBytes - iconsFont;
    causes.add(SizeCause(
      code: 'ASSET002',
      titleEn: 'Fonts take ${humanBytes(fontBytes)}',
      titleAr: 'الخطوط واخدة ${humanBytes(fontBytes)}',
      atStakeBytes: fontBytes,
      savingBytes: null,
      actionEn:
          'subset the app fonts to the glyphs you draw (pyftsubset, see the commands below)',
      actionAr:
          'اقتصر خطوط التطبيق على الحروف المستخدمة (pyftsubset، الأوامر تحت)',
      detailEn: appFonts == 0
          ? 'All of it is MaterialIcons, which a release build already shakes down to the icons '
              'the app draws. Nothing to subset by hand here.'
          : '${humanBytes(appFonts)} of app fonts (${fonts.where((e) => !e.path.toLowerCase().contains('materialicons')).take(3).map((e) => '${e.path.split('/').last} ${humanBytes(e.bytes)}').join(', ')}) '
              '${iconsFont > 0 ? 'plus ${humanBytes(iconsFont)} of MaterialIcons, which a release build already shakes down to what is used' : ''}. '
              'Subsetting a Latin+Arabic font to the glyphs the app draws usually removes most of it; '
              'the saving is only known after the subset is built, so it is not claimed here.',
      detailAr: appFonts == 0
          ? 'كله MaterialIcons، وبناء الـrelease بيقصه على الأيقونات المستخدمة فعلاً. مفيش حاجة تتقص هنا.'
          : '${humanBytes(appFonts)} خطوط تطبيق، والباقي MaterialIcons وبناء الـrelease بيقصه. '
              'المكسب الحقيقي بيتعرف بعد ما تعمل الـsubset، فمش بنكتبه هنا.',
    ));
  }

  // --- model files ---------------------------------------------------------------
  final models = entries
      .where((e) => RegExp(r'\.(onnx|tflite|pt|bin)$', caseSensitive: false)
          .hasMatch(e.path))
      .where((e) => e.bytes > 2 * 1000 * 1000)
      .toList()
    ..sort((a, b) => b.bytes.compareTo(a.bytes));
  final modelBytes = models.fold<int>(0, (sum, e) => sum + e.bytes);
  if (modelBytes > 0) {
    causes.add(SizeCause(
      code: 'ASSET003',
      titleEn:
          'Model files: ${models.length} over 2 MB, ${humanBytes(modelBytes)} in total',
      titleAr:
          'ملفات الموديل: ${models.length} فوق 2 ميجا، ${humanBytes(modelBytes)} الإجمالي',
      atStakeBytes: modelBytes,
      savingBytes: null,
      actionEn:
          'quantize to int8 (see the commands below); a float32 model usually loses most of its bytes',
      actionAr:
          'اعمل quantize لـint8 (الأوامر تحت)؛ موديل float32 غالباً بيفقد أغلب حجمه',
      detailEn:
          'Biggest: ${models.take(3).map((e) => '${e.path.split('/').last} ${humanBytes(e.bytes)}').join(', ')}. '
          'Quantization changes accuracy, so it is a change to test, not a cleanup.',
      detailAr:
          'الأكبر: ${models.take(3).map((e) => '${e.path.split('/').last} ${humanBytes(e.bytes)}').join(', ')}. '
          'الـquantization بيغيّر الدقة، فهو تغيير محتاج اختبار.',
    ));
  }

  // Biggest known saving first; anything with no number yet ranks below by size.
  causes.sort((a, b) => b.weight.compareTo(a.weight));
  return causes;
}

/// Human-readable report, in the same two languages as the rest of the tool.
String renderSizeReport(SizeReport report, {required bool arabic}) {
  final b = StringBuffer();
  final kind = report.isBundle
      ? 'AAB'
      : (report.path.toLowerCase().endsWith('.ipa') ? 'IPA' : 'APK');
  if (arabic) {
    b.writeln('# تحليل حجم الـ$kind');
    b.writeln();
    b.writeln('- الملف: `${p.basename(report.path)}`');
    b.writeln('- الحجم على القرص: ${humanBytes(report.totalBytes)} (مضغوط)');
    b.writeln('- المحتوى قبل الضغط: ${humanBytes(report.contentBytes)} - '
        'النسب تحت محسوبة عليه، عشان مجموعها 100%');
    b.writeln('- $unitsNoteAr');
    b.writeln();
    b.writeln('## مرتب بالأثر');
    b.writeln();
    if (report.causes.isEmpty) {
      b.writeln('مفيش حاجة باينة تستاهل التصليح.');
      b.writeln();
    } else {
      b.writeln('| # | السبب | على المحك | المكسب المتوقع | اعمل إيه |');
      b.writeln('|---|---|---|---|---|');
      for (var i = 0; i < report.causes.length; i++) {
        final c = report.causes[i];
        final saving = c.savingBytes != null
            ? humanBytes(c.savingBytes!)
            : (c.code == 'ASSET001'
                ? 'بيتقاس بـ--fix'
                : 'مش بنكتبه قبل القياس');
        b.writeln(
            '| ${i + 1} | ${c.titleAr} | ${humanBytes(c.atStakeBytes)} | $saving | `${c.actionAr}` |');
      }
      b.writeln();
      if (report.knownSaving > 0) {
        b.writeln('مجموع اللي متأكد إنه بيتشال من غير ما تغيّر التطبيق: '
            '**${humanBytes(report.knownSaving)}** من ${humanBytes(report.totalBytes)}.');
        b.writeln();
      }
      for (final c in report.causes) {
        if (c.detailAr.isEmpty) continue;
        b.writeln('- **${c.code}** ${c.detailAr}');
      }
      b.writeln();
    }
    b.writeln('## التوزيع');
    b.writeln();
    b.writeln('| الجزء | الحجم | النسبة |');
    b.writeln('|---|---|---|');
    for (final e in _sorted(report.byCategory)) {
      b.writeln('| ${e.key} | ${humanBytes(e.value)} | '
          '${(e.value * 100 / report.contentBytes).toStringAsFixed(1)}% |');
    }
    b.writeln();
    b.writeln('## أكبر الملفات');
    b.writeln();
    b.writeln('| الملف | الحجم |');
    b.writeln('|---|---|');
    for (final e in report.top()) {
      b.writeln('| `${e.path}` | ${humanBytes(e.bytes)} |');
    }
    b.writeln();
    b.write(renderReadyCommands(report, arabic: true));
  } else {
    b.writeln('# $kind size breakdown');
    b.writeln();
    b.writeln('- File: `${p.basename(report.path)}`');
    b.writeln('- On disk: ${humanBytes(report.totalBytes)} (compressed zip)');
    b.writeln(
        '- Content before compression: ${humanBytes(report.contentBytes)} - '
        'the shares below are of this, so they add up to 100%');
    b.writeln('- $unitsNoteEn');
    b.writeln();
    b.writeln('## Ranked by impact');
    b.writeln();
    if (report.causes.isEmpty) {
      b.writeln('Nothing in this build stands out as removable weight.');
      b.writeln();
    } else {
      b.writeln('| # | Cause | At stake | Saving | Do this |');
      b.writeln('|---|---|---|---|---|');
      for (var i = 0; i < report.causes.length; i++) {
        final c = report.causes[i];
        final saving = c.savingBytes != null
            ? humanBytes(c.savingBytes!)
            : (c.code == 'ASSET001'
                ? 'measured by --fix'
                : 'not claimed before it is built');
        b.writeln(
            '| ${i + 1} | ${c.titleEn} | ${humanBytes(c.atStakeBytes)} | $saving | `${c.actionEn}` |');
      }
      b.writeln();
      if (report.knownSaving > 0) {
        b.writeln('Removable without changing the app: '
            '**${humanBytes(report.knownSaving)}** of ${humanBytes(report.totalBytes)}.');
        b.writeln();
      }
      for (final c in report.causes) {
        if (c.detailEn.isEmpty) continue;
        b.writeln('- **${c.code}** ${c.detailEn}');
      }
      b.writeln();
    }
    b.writeln('## Where the bytes are');
    b.writeln();
    b.writeln('| Part | Size | Share |');
    b.writeln('|---|---|---|');
    for (final e in _sorted(report.byCategory)) {
      b.writeln('| ${e.key} | ${humanBytes(e.value)} | '
          '${(e.value * 100 / report.contentBytes).toStringAsFixed(1)}% |');
    }
    b.writeln();
    b.writeln('## Largest entries');
    b.writeln();
    b.writeln('| Entry | Size |');
    b.writeln('|---|---|');
    for (final e in report.top()) {
      b.writeln('| `${e.path}` | ${humanBytes(e.bytes)} |');
    }
    b.writeln();
    b.write(renderReadyCommands(report, arabic: false));
  }
  return b.toString();
}

List<MapEntry<String, int>> _sorted(Map<String, int> m) {
  final list = m.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  return list;
}

Map<String, Object?> sizeJson(SizeReport report) => {
      'artifact': report.path,
      'kind': report.isBundle
          ? 'aab'
          : (report.path.toLowerCase().endsWith('.ipa') ? 'ipa' : 'apk'),
      'totalBytes': report.totalBytes,
      'contentBytes': report.contentBytes,
      'byCategory': report.byCategory,
      'categories': [
        for (final e
            in (report.byCategory.entries.toList()
              ..sort((a, b) => b.value.compareTo(a.value))))
          {
            'key': e.key,
            'label': Loc(e.key, categoryLabelAr(e.key)).toJson(),
            'bytes': e.value,
          }
      ],
      'top': [
        for (final e in report.top()) {'path': e.path, 'bytes': e.bytes}
      ],
      'causes': [
        for (final c in report.causes)
          {
            'code': c.code,
            'title': Loc(c.titleEn, c.titleAr).toJson(),
            'atStakeBytes': c.atStakeBytes,
            'savingBytes': c.savingBytes,
            'action': Loc(c.actionEn, c.actionAr).toJson(),
            'detail': Loc(c.detailEn, c.detailAr).toJson(),
          }
      ],
      'knownSavingBytes': report.knownSaving,
      'findings': Loc.listToJson(report.findings),
    };

/// What grew between two builds, attributed to entries and to the family that
/// owns them.
///
/// Two totals side by side say nothing about what to fix. This groups entries by
/// family - a native library across ABIs, a package's assets, a font family, a
/// model file - and reports the families that grew, so a 84 MB duplicated
/// onnxruntime shows up as one line with the ABI duplication inside it.
Report compareArtifacts(String beforePath, String afterPath) {
  final before = analyzeArtifact(beforePath);
  final after = analyzeArtifact(afterPath);
  final beforeEntries = {for (final e in before.entries) e.path: e.bytes};
  final afterEntries = {for (final e in after.entries) e.path: e.bytes};

  final grew = <String, int>{};
  final added = <String, int>{};
  final removed = <String, int>{};
  for (final e in afterEntries.entries) {
    final was = beforeEntries[e.key] ?? 0;
    final delta = e.value - was;
    if (delta > 0) grew[e.key] = delta;
  }
  for (final e in afterEntries.entries) {
    if (!beforeEntries.containsKey(e.key)) added[e.key] = e.value;
  }
  for (final e in beforeEntries.entries) {
    if (!afterEntries.containsKey(e.key)) removed[e.key] = e.value;
  }

  // Family: a native library by name across ABIs, otherwise the directory that
  // owns the file, so a package's assets group together.
  String familyOf(String path) {
    final lib = RegExp(r'(?:^|/)lib/([^/]+)/(.+)$').firstMatch(path);
    if (lib != null) return 'native: ${lib.group(2)} (all ABIs)';
    final p0 = path.replaceAll(RegExp(r'^base/'), '');
    if (p0.startsWith('assets/flutter_assets/packages/')) {
      final parts = p0.split('/');
      if (parts.length > 4) return 'package assets: ${parts[3]}';
    }
    final dir = p0.contains('/') ? p0.substring(0, p0.lastIndexOf('/')) : '.';
    return 'path: $dir';
  }

  final byFamily = <String, int>{};
  // The biggest single entry inside each family, so the recommendation can name
  // the file rather than only the group.
  final familyTop = <String, MapEntry<String, int>>{};
  for (final e in grew.entries) {
    final f = familyOf(e.key);
    byFamily[f] = (byFamily[f] ?? 0) + e.value;
    final top = familyTop[f];
    if (top == null || e.value > top.value) familyTop[f] = e;
  }
  final familyList = byFamily.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final entryList = grew.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));

  final totalDelta = after.totalBytes - before.totalBytes;
  final findings = <Finding>[];
  for (final f in familyList.take(8)) {
    final top = familyTop[f.key]!;
    findings.add(Finding(
      id: 'GROWTH001',
      type: 'size',
      severity: f.value > 5000000 ? 'high' : 'medium',
      confidence: Confidence.proven,
      location: Location(file: f.key, line: 0),
      recommendation: Loc(
          'This family grew by ${humanBytes(f.value)}; the largest single entry is '
              '`${top.key}` at +${humanBytes(top.value)}. Check what was added there before '
              'looking at anything smaller.',
          'العائلة دي كبرت ${humanBytes(f.value)}؛ أكبر ملف جوّاها `${top.key}` بزيادة '
              '${humanBytes(top.value)}. شوف اللي اتضاف هناك قبل أي حاجة أصغر.'),
      evidence: {
        'title': Loc('Grew: ${f.key}', 'كبر: ${f.key}'),
        'detail': Loc(
            '${humanBytes(f.value)} more than the previous build, across '
                '${grew.keys.where((k) => familyOf(k) == f.key).length} '
                '${grew.keys.where((k) => familyOf(k) == f.key).length == 1 ? 'entry' : 'entries'}',
            '${humanBytes(f.value)} أكتر من البناء اللي قبله، على '
                '${grew.keys.where((k) => familyOf(k) == f.key).length} ملف'),
      },
    ));
  }

  String table({required bool arabic}) {
    final b = StringBuffer();
    b.writeln(arabic ? '| العائلة | الزيادة |' : '| Family | Growth |');
    b.writeln('|---|---|');
    for (final f in familyList.take(12)) {
      b.writeln('| ${f.key} | +${humanBytes(f.value)} |');
    }
    b.writeln();
    b.writeln(arabic ? '| الملف | الزيادة |' : '| Entry | Growth |');
    b.writeln('|---|---|');
    for (final e in entryList.take(12)) {
      b.writeln('| `${e.key}` | +${humanBytes(e.value)} |');
    }
    if (removed.isNotEmpty) {
      final gone = removed.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      b.writeln();
      b.writeln(arabic ? '| اتشال | الحجم |' : '| Removed | Size |');
      b.writeln('|---|---|');
      for (final e in gone.take(6)) {
        b.writeln('| `${e.key}` | -${humanBytes(e.value)} |');
      }
    }
    return b.toString();
  }

  return Report(
    command: 'size --compare',
    titleEn: 'Size change between builds',
    titleAr: 'تغيّر الحجم بين البناءين',
    summary: [
      Loc('Before: `${p.basename(beforePath)}` ${humanBytes(before.totalBytes)}',
          'قبل: `${p.basename(beforePath)}` ${humanBytes(before.totalBytes)}'),
      Loc('After: `${p.basename(afterPath)}` ${humanBytes(after.totalBytes)}',
          'بعد: `${p.basename(afterPath)}` ${humanBytes(after.totalBytes)}'),
      Loc('Delta: ${totalDelta >= 0 ? '+' : ''}${humanBytes(totalDelta.abs())}',
          'الفرق: ${totalDelta >= 0 ? '+' : ''}${humanBytes(totalDelta.abs())}'),
      Loc('New entries: ${added.length} · removed: ${removed.length}',
          'ملفات جديدة: ${added.length} · متشالة: ${removed.length}'),
    ],
    findings: findings,
    sections: [
      ReportSection(
        titleEn: 'What grew',
        titleAr: 'اللي كبر',
        bodyEn: table(arabic: false),
        bodyAr: table(arabic: true),
      ),
    ],
    facts: {
      'beforeBytes': before.totalBytes,
      'afterBytes': after.totalBytes,
      'deltaBytes': totalDelta,
      'addedEntries': added.length,
      'removedEntries': removed.length,
      'families': [
        for (final f in familyList.take(12)) {'family': f.key, 'bytes': f.value}
      ],
      'entries': [
        for (final e in entryList.take(20)) {'path': e.key, 'bytes': e.value}
      ],
    },
    showFindingTable: true,
  );
}
