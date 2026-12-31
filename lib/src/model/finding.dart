/// The one finding schema every module emits.
///
/// `scan`, `size`, `measure`, `config`, `budget` and every command added later
/// produce [Finding]s and nothing bespoke, so the report renderer, the JSON
/// contract, SARIF and the baseline comparison each have exactly one shape to
/// handle.
///
/// Rules for the fields:
/// - [id] is the rule or cause code. It is stable across runs and is what a
///   suppression comment names.
/// - [evidence] holds the machine facts behind the finding: numbers, paths,
///   snippets. Prose inside it is [Loc], so it is bilingual like the rest.
/// - [confidence] says how sure the rule is. A rule that reasons from a name or
///   a pattern says [Confidence.likely] or [Confidence.guess]; only a rule that
///   proves the problem from the code says [Confidence.proven].
/// - [location] is where a person has to look. Commands that have no file (a
///   size cause, a frame-time regression) leave it null and put the subject in
///   [evidence].
library;

import '../util/localized.dart';

enum Confidence { proven, likely, guess }

const Map<Confidence, String> confidenceEn = {
  Confidence.proven: 'proven',
  Confidence.likely: 'likely',
  Confidence.guess: 'guess',
};

const Map<Confidence, String> confidenceAr = {
  Confidence.proven: 'مؤكد',
  Confidence.likely: 'مرجّح',
  Confidence.guess: 'تخمين',
};

class Location {
  const Location({required this.file, required this.line, this.column});

  final String file;
  final int line;
  final int? column;

  /// `file:line` for source findings. Findings that are about a file, a family
  /// or an artifact rather than a source position carry line 0, and print as the
  /// name alone: `libapp.so:0` is noise, `libapp.so` is the answer.
  String get address => line == 0 ? file : '$file:$line';

  Map<String, Object?> toJson() => {
        'file': file,
        'line': line,
        if (column != null) 'column': column,
      };
}

class Finding {
  Finding({
    required this.id,
    required this.type,
    required this.severity,
    required this.confidence,
    required this.recommendation,
    this.screen,
    this.location,
    this.evidence = const {},
    this.possibleCause,
    this.fixAvailable = false,
  });

  final String id;

  /// The family: memory, performance, size, build, network, startup, cpu, ...
  final String type;

  /// high | medium | low | info
  final String severity;
  final Confidence confidence;
  final String? screen;
  final Location? location;
  final Map<String, Object?> evidence;
  final Loc? possibleCause;
  final Loc recommendation;
  final bool fixAvailable;

  Map<String, Object?> toJson() => {
        'id': id,
        'type': type,
        // A title at the top level too, so a consumer that only wants "what is
        // this" does not have to know where the rule put it.
        if (evidence['title'] is Loc)
          'title': (evidence['title'] as Loc).toJson(),
        'severity': severity,
        'confidence': confidence.name,
        if (screen != null) 'screen': screen,
        'location': location?.toJson(),
        'evidence': {
          for (final e in evidence.entries)
            e.key: e.value is Loc ? (e.value as Loc).toJson() : e.value
        },
        if (possibleCause != null) 'possibleCause': possibleCause!.toJson(),
        'recommendation': recommendation.toJson(),
        'fixAvailable': fixAvailable,
      };

  /// Rank used for ordering: severity first, then confidence, then a location so
  /// findings in a file stay grouped and stable.
  int get rank {
    const sev = {'high': 0, 'medium': 1, 'low': 2, 'info': 3};
    final s = sev[severity] ?? 3;
    final c = Confidence.values.indexOf(confidence);
    return s * 100 + c * 10 + (location == null ? 9 : 0);
  }
}
