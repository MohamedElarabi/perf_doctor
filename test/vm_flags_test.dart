import 'package:perf_doctor/src/util/vm_flags.dart';
import 'package:test/test.dart';
import 'package:vm_service/vm_service.dart';

Flag _flag(String name, String value) => Flag(name: name, valueAsString: value);

void main() {
  group('build mode flag', () {
    test('matches the underscore spelling the VM service returns', () {
      expect(assertsFromFlags([_flag('enable_asserts', 'true')]), isTrue);
      expect(assertsFromFlags([_flag('enable_asserts', 'false')]), isFalse);
    });

    test('matches the hyphenated spelling as well', () {
      expect(assertsFromFlags([_flag('enable-asserts', 'true')]), isTrue);
      expect(assertsFromFlags([_flag('enable-asserts', 'false')]), isFalse);
    });

    test('is null when the VM does not report the flag', () {
      expect(assertsFromFlags([_flag('pause_isolates_on_start', 'false')]),
          isNull);
      expect(assertsFromFlags(const <Flag>[]), isNull);
      expect(assertsFromFlags(null), isNull);
    });

    test('does not match a longer name that only contains the words', () {
      expect(
          assertsFromFlags([_flag('enable_asserts_verbose', 'true')]), isNull);
    });
  });
}
