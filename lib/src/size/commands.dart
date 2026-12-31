import 'artifact.dart';
import '../util/units.dart';

/// The fixes that live outside this tool: build flags, font subsetting and model
/// quantization. Each command carries the number it is aiming at, taken from the
/// artifact that was just analysed, so it is not a generic checklist.
String renderReadyCommands(SizeReport report, {required bool arabic}) {
  final b = StringBuffer();
  final causes = {for (final c in report.causes) c.code: c};

  final fontCause = causes['ASSET002'];
  final modelCause = causes['ASSET003'];

  final modelFiles = report.entries
      .where((e) =>
          RegExp(r'\.(onnx|tflite)$', caseSensitive: false).hasMatch(e.path))
      .toList()
    ..sort((a, b) => b.bytes.compareTo(a.bytes));
  final fontFiles = report.entries
      .where(
          (e) => RegExp(r'\.(ttf|otf)$', caseSensitive: false).hasMatch(e.path))
      .where((e) => !e.path.toLowerCase().contains('materialicons'))
      .toList()
    ..sort((a, b) => b.bytes.compareTo(a.bytes));

  final lines = <String>[];
  String target(int? bytes) =>
      bytes == null ? '' : '  # targets ${humanBytes(bytes)}';

  // Build flags are not printed here on purpose: `size --fix --build` runs them
  // and measures the result. Only the fixes that need Python tooling stay as
  // commands, and they are labelled as such.
  if (fontCause != null && fontFiles.isNotEmpty) {
    lines.add('pip install fonttools');
    lines.add('pyftsubset ${fontFiles.first.path.split('/').last} '
        '--text-file=assets/strings.txt '
        '--output-file=${fontFiles.first.path.split('/').last.replaceAll('.ttf', '-subset.ttf')}'
        '${target(fontCause.atStakeBytes)}  # subset to the glyphs you actually draw');
  }
  if (modelCause != null && modelFiles.isNotEmpty) {
    final model = modelFiles.first.path.split('/').last;
    lines.add('pip install onnxruntime');
    lines.add(
        'python -m onnxruntime.quantization.preprocess --input $model --output model-pre.onnx');
    lines.add(
        'python -m onnxruntime.quantization.quantize_dynamic --input model-pre.onnx '
        '--output model-int8.onnx --weight_type QInt8'
        '${target(modelCause.atStakeBytes)}  # accuracy must be re-tested after this');
  }
  if (lines.isEmpty) return '';

  if (arabic) {
    b.writeln('## الحاجتين اللي الأداة مش بتعملهم');
    b.writeln();
    b.writeln(
        'الأوامر دي جاهزة للنسخ. الرقم جنب كل أمر هو اللي بيستهدفه من تحليل '
        'الملف ده، مش تقدير عام.');
    b.writeln();
    b.writeln('```bash');
    for (final l in lines) {
      b.writeln(l);
    }
    b.writeln('```');
    b.writeln();
    b.writeln(
        'بعد أي بناء، شغّل `perf_doctor size` تاني على الملف الجديد وقارن - '
        'الرقم الحقيقي هو اللي هيطلع ساعتها، مش اللي مكتوب هنا.');
    b.writeln();
  } else {
    b.writeln('## The two things this tool cannot do for you');
    b.writeln();
    b.writeln(
        'Font subsetting and model quantization need Python tooling, so they are commands '
        'to run, not fixes this tool applies. Everything else in this report is either done by '
        '`size --fix` or is a build flag it runs with `--build`. The number beside each command '
        'is what it aims at in *this* artifact, not a generic claim.');
    b.writeln();
    b.writeln('```bash');
    for (final l in lines) {
      b.writeln(l);
    }
    b.writeln('```');
    b.writeln();
    b.writeln(
        'After any rebuild, run `perf_doctor size` on the new file and compare. '
        'The saving is real when the second number is smaller, not before.');
    b.writeln();
  }
  return b.toString();
}
