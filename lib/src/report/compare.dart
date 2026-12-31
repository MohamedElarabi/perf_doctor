/// Before/after comparison, so a fix is a number and not a claim.
library;

import 'dart:convert';
import 'dart:io';

/// Reads a baseline written by `perf_doctor baseline --write`.
Map<String, dynamic>? readBaseline(String path) {
  final file = File(path);
  if (!file.existsSync()) return null;
  try {
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map<String, dynamic>) return null;
    // A baseline written by the current version has `findings`; keep the map as
    // it is and let _ruleCounts read both shapes.
    return decoded;
  } catch (_) {
    return null;
  }
}

/// Rules whose count went up since the baseline, and rules that appeared where
/// the baseline had none. This is the regression set a CI budget fails on.
List<Map<String, Object?>> regressions(Map<String, Object?> delta) {
  final issues = delta['issues'] as Map<String, Object?>?;
  if (issues == null) return const [];
  final byRule = issues['byRule'] as List? ?? const [];
  final out = <Map<String, Object?>>[];
  for (final row in byRule) {
    final m = (row as Map).cast<String, Object?>();
    final before = (m['before'] as num?) ?? 0;
    final after = (m['after'] as num?) ?? 0;
    if (after > before) out.add(m);
  }
  return out;
}

/// Compares two report JSON maps (from `scan --json` or `measure --json`).
Map<String, Object?> compareReports(
    Map<String, dynamic> before, Map<String, dynamic> after) {
  final out = <String, Object?>{};

  if (before.containsKey('issues') ||
      after.containsKey('issues') ||
      before.containsKey('findings') ||
      after.containsKey('findings')) {
    final b = _ruleCounts(before);
    final a = _ruleCounts(after);
    final codes = {...b.keys, ...a.keys}.toList()..sort();
    out['issues'] = {
      'before': b.values.fold<int>(0, (s, v) => s + v),
      'after': a.values.fold<int>(0, (s, v) => s + v),
      'byRule': [
        for (final code in codes)
          {'rule': code, 'before': b[code] ?? 0, 'after': a[code] ?? 0}
      ],
    };
  }

  if (before.containsKey('frames') || after.containsKey('frames')) {
    out['frames'] = {
      'before': before['frames'],
      'after': after['frames'],
    };
  }
  if (before.containsKey('memory') || after.containsKey('memory')) {
    final bm = (before['memory'] as Map?)?.cast<String, dynamic>() ?? {};
    final am = (after['memory'] as Map?)?.cast<String, dynamic>() ?? {};
    out['memory'] = {
      'heapBefore': bm['heapAfter'],
      'heapAfter': am['heapAfter'],
      'deltaBytes':
          ((am['heapAfter'] as num?) ?? 0) - ((bm['heapAfter'] as num?) ?? 0),
    };
  }
  if (before.containsKey('totalBytes') || after.containsKey('totalBytes')) {
    out['size'] = {
      'before': before['totalBytes'],
      'after': after['totalBytes'],
      'delta': ((after['totalBytes'] as num?) ?? 0) -
          ((before['totalBytes'] as num?) ?? 0),
    };
  }
  return out;
}

Map<String, int> _ruleCounts(Map<String, dynamic> report) {
  final counts = <String, int>{};
  // New reports carry `findings` (one schema for every command); older ones and
  // stored baselines carry `issues`. Both are read so a baseline taken before
  // the schema change still compares.
  for (final key in ['findings', 'issues']) {
    final list = report[key];
    if (list is! List) continue;
    for (final i in list) {
      if (i is! Map) continue;
      final code = i['id'] ?? i['rule'];
      if (code is String) counts[code] = (counts[code] ?? 0) + 1;
    }
  }
  return counts;
}

String renderCompare(Map<String, Object?> delta, {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(arabic ? '# قبل وبعد' : '# Before and after');
  b.writeln();
  final issues = delta['issues'] as Map<String, Object?>?;
  if (issues != null) {
    b.writeln(arabic
        ? '- مشاكل: ${issues['before']} قبل · ${issues['after']} بعد'
        : '- Issues: ${issues['before']} before · ${issues['after']} after');
    final byRule = issues['byRule'] as List?;
    if (byRule != null) {
      b.writeln();
      b.writeln(
          arabic ? '| القاعدة | قبل | بعد |' : '| Rule | Before | After |');
      b.writeln('|---|---|---|');
      for (final row in byRule) {
        final m = row as Map;
        b.writeln('| ${m['rule']} | ${m['before']} | ${m['after']} |');
      }
    }
    b.writeln();
  }
  final frames = delta['frames'] as Map<String, Object?>?;
  if (frames != null) {
    final bf = frames['before'] as Map?;
    final af = frames['after'] as Map?;
    if (bf != null && af != null) {
      b.writeln(arabic ? '## الفريمات' : '## Frames');
      b.writeln();
      b.writeln(
          arabic ? '| المقياس | قبل | بعد |' : '| Metric | Before | After |');
      b.writeln('|---|---|---|');
      for (final key in [
        'count',
        'janky',
        'buildP50Ms',
        'buildP95Ms',
        'rasterP95Ms'
      ]) {
        b.writeln('| $key | ${bf[key]} | ${af[key]} |');
      }
      b.writeln();
    }
  }
  final memory = delta['memory'] as Map<String, Object?>?;
  if (memory != null) {
    b.writeln(arabic
        ? '- heap: ${memory['heapBefore']} بايت قبل · ${memory['heapAfter']} بعد '
            '(الفرق ${memory['deltaBytes']})'
        : '- heap: ${memory['heapBefore']} bytes before · ${memory['heapAfter']} after '
            '(delta ${memory['deltaBytes']})');
    b.writeln();
  }
  final size = delta['size'] as Map<String, Object?>?;
  if (size != null) {
    b.writeln(arabic
        ? '- الحجم: ${size['before']} بايت قبل · ${size['after']} بعد (الفرق ${size['delta']})'
        : '- size: ${size['before']} bytes before · ${size['after']} after (delta ${size['delta']})');
    b.writeln();
  }
  return b.toString();
}
