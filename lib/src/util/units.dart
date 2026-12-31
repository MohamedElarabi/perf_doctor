/// Byte formatting, kept in one place so every report prints sizes the same way.
///
/// These are decimal (SI) units: 1 KB = 1,000 bytes, 1 MB = 1,000,000. That is
/// the number a reader gets when they divide the byte count by a million, and
/// the number file managers and app stores show. Binary units would have to be
/// labelled MiB to be honest, and mixing the two bases is how a 133,998,404-byte
/// APK gets printed as "127.8 MB".
library;

const String unitsNoteEn = 'Sizes use decimal units: 1 MB = 1,000,000 bytes.';
const String unitsNoteAr = 'الأحجام بوحدات عشرية: 1 ميجابايت = 1,000,000 بايت.';

String humanBytes(int bytes) {
  if (bytes >= 1000000000) {
    return '${(bytes / 1000000000).toStringAsFixed(2)} GB';
  }
  if (bytes >= 1000000) return '${(bytes / 1000000).toStringAsFixed(1)} MB';
  if (bytes >= 1000) return '${(bytes / 1000).toStringAsFixed(1)} KB';
  return '$bytes B';
}

String humanMb(int bytes) => '${(bytes / 1000000).toStringAsFixed(1)} MB';
