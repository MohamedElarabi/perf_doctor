/// A string a person reads, in both languages the tool ships.
///
/// Machine facts (paths, byte counts, rule codes, statuses) stay plain values in
/// JSON; anything written for a human travels as `{"en": ..., "ar": ...}` so a
/// consumer never has to choose a language or receive English inside an Arabic
/// report.
library;

class Loc {
  const Loc(this.en, this.ar);

  final String en;
  final String ar;

  Map<String, String> toJson() => {'en': en, 'ar': ar};

  static List<Map<String, String>> listToJson(List<Loc> values) =>
      [for (final v in values) v.toJson()];
}
