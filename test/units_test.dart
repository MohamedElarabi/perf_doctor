import 'package:perf_doctor/perf_doctor.dart';
import 'package:test/test.dart';

void main() {
  test('formats sizes in decimal units, matching the byte count', () {
    // The reported case: a 133,998,404-byte APK is 134 MB, not 127.8 MB.
    expect(humanBytes(133998404), '134.0 MB');
    expect(humanBytes(46890169), '46.9 MB');
    expect(humanBytes(1000000), '1.0 MB');
    expect(humanBytes(999999), '1000.0 KB');
    expect(humanBytes(1500), '1.5 KB');
    expect(humanBytes(999), '999 B');
    expect(humanBytes(2000000000), '2.00 GB');
    expect(humanMb(4000000), '4.0 MB');
  });
}
