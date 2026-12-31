import '../util/localized.dart';

/// Network records with the content taken out.
///
/// Some traffic carries what nobody should have to hand to a tool: a URL with a
/// session token in the query, a body with a name and an address. Privacy mode
/// keeps what a performance report actually needs - how long, how big, which
/// screen, which method - and drops everything that identifies a person.
///
/// The drop is structural, not cosmetic: the URL keeps its scheme and host, the
/// path segments are hashed to a stable short label so repeats still group
/// together, and the query, headers and body are removed rather than masked.
class PrivacyMode {
  const PrivacyMode({this.keepPathShape = false});

  /// Keep how many path segments there were (not what they said).
  final bool keepPathShape;

  /// Rewrites one recorded request.
  Map<String, Object?> redact(Map<dynamic, dynamic> request) {
    final raw = request['url']?.toString() ?? '';
    final uri = Uri.tryParse(raw);
    final host = uri?.host ?? '';
    final out = <String, Object?>{
      'url': uri == null ? 'unparseable' : '${uri.scheme}://$host',
      'method': request['method'] ?? 'GET',
      'ms': request['ms'] ?? 0,
      'bytes': request['bytes'] ?? 0,
      'screen': request['screen'] ?? 'unknown',
      'redacted': true,
    };
    if (keepPathShape && uri != null && uri.pathSegments.isNotEmpty) {
      out['pathSegments'] = uri.pathSegments.length;
    }
    // A stable label so two calls to the same path still group as repeats
    // without the path itself being readable.
    if (uri != null && uri.path.isNotEmpty && uri.path != '/') {
      out['pathLabel'] = 'path#${_stableHash(uri.path)}';
    }
    return out;
  }

  /// Redacts a whole requests file, keeping its shape.
  Map<String, Object?> redactFile(Map<String, Object?> json) {
    final list = (json['requests'] as List? ?? const []);
    return {
      ...json,
      'requests': [for (final r in list.whereType<Map>()) redact(r)],
      'privacy': {
        'mode': 'on',
        'kept': ['scheme', 'host', 'method', 'ms', 'bytes', 'screen'],
        'dropped': ['path', 'query', 'headers', 'body', 'cookies'],
      },
    };
  }

  Loc get note => const Loc(
        'Privacy mode is on: the report has timing, size and screen for each call, and no path, '
            'query, header or body. Two calls to the same path are grouped by a hash of the path, '
            'not by the path itself.',
        'وضع الخصوصية شغال: التقرير فيه الوقت والحجم والشاشة لكل طلب، ومن غير المسار أو '
            'الاستعلام أو الهيدرز أو الجسم. الطلبات على نفس المسار بتتجمع بهاش المسار، مش بالمسار.',
      );
}

/// FNV-1a, 32-bit: short, stable across runs, and not reversible by looking at it.
String _stableHash(String input) {
  var hash = 0x811c9dc5;
  for (final unit in input.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash.toRadixString(16).padLeft(8, '0').substring(0, 6);
}
