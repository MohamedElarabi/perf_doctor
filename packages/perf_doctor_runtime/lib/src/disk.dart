import 'dart:io';

/// One category of stored bytes.
class DiskCategory {
  DiskCategory(this.name, this.bytes, this.files);
  final String name;
  final int bytes;
  final int files;

  Map<String, Object?> toJson() => {'category': name, 'bytes': bytes, 'files': files};
}

/// A single large file, so the report can name what is actually there.
class DiskFile {
  DiskFile(this.path, this.bytes);
  final String path;
  final int bytes;
}

/// What the app is storing, and where.
///
/// Install size and app-data size are different numbers: the APK/IPA is what
/// the store installed, and this is what the app wrote afterwards. Growth over
/// days is almost always this, not the app itself.
class DiskReport {
  DiskReport({
    required this.categories,
    required this.biggest,
    required this.totalBytes,
    required this.walkedDirs,
    required this.truncated,
  });

  final List<DiskCategory> categories;
  final List<DiskFile> biggest;
  final int totalBytes;
  final List<String> walkedDirs;
  final bool truncated;

  Map<String, Object?> toJson() => {
        'totalBytes': totalBytes,
        'categories': [for (final c in categories) c.toJson()],
        'biggest': [
          for (final f in biggest) {'path': f.path, 'bytes': f.bytes}
        ],
        'walkedDirs': walkedDirs,
        'truncated': truncated,
      };
}

/// Walks the directories the app hands it. No plugin, no platform channel:
/// whatever the app can name, this can measure.
abstract final class DiskUsage {
  static const Set<String> _image = {'png', 'jpg', 'jpeg', 'webp', 'gif', 'heic', 'bmp'};
  static const Set<String> _db = {'db', 'sqlite', 'sqlite3', 'realm', 'hive', 'mdb', 'box'};
  static const Set<String> _log = {'log', 'txt', 'trace'};

  static String categoryOf(String path, String rootPath) {
    final lower = path.toLowerCase();
    final ext = lower.contains('.') ? lower.split('.').last : '';
    if (_image.contains(ext)) return 'images';
    if (_db.contains(ext)) return 'databases';
    if (_log.contains(ext)) return 'logs and text';
    if (lower.contains('/cache/') || lower.endsWith('/cache')) return 'cache files';
    if (lower.contains('download')) return 'downloads';
    if (lower.contains('/tmp/') || lower.contains('/temp/')) return 'temp files';
    return 'other';
  }

  /// Reads sizes only; it never opens a file's contents.
  static Future<DiskReport> scan(
    List<Directory> dirs, {
    int maxFiles = 20000,
    int topFiles = 10,
  }) async {
    final byCategory = <String, List<int>>{};
    final files = <DiskFile>[];
    final walked = <String>[];
    var total = 0;
    var count = 0;
    var truncated = false;

    for (final dir in dirs) {
      if (!dir.existsSync()) continue;
      walked.add(dir.path);
      try {
        await for (final entity in dir.list(recursive: true, followLinks: false)) {
          if (entity is! File) continue;
          count++;
          if (count > maxFiles) {
            truncated = true;
            break;
          }
          int size;
          try {
            size = entity.lengthSync();
          } catch (_) {
            continue;
          }
          total += size;
          final category = categoryOf(entity.path, dir.path);
          byCategory.putIfAbsent(category, () => <int>[0, 0]);
          byCategory[category]![0] += size;
          byCategory[category]![1] += 1;
          files.add(DiskFile(entity.path, size));
        }
      } catch (_) {
        // A directory we cannot read is reported by omission, not by a crash.
      }
      if (truncated) break;
    }

    final categories = [
      for (final entry in byCategory.entries)
        DiskCategory(entry.key, entry.value[0], entry.value[1])
    ]..sort((a, b) => b.bytes.compareTo(a.bytes));
    files.sort((a, b) => b.bytes.compareTo(a.bytes));

    return DiskReport(
      categories: categories,
      biggest: files.take(topFiles).toList(),
      totalBytes: total,
      walkedDirs: walked,
      truncated: truncated,
    );
  }
}
