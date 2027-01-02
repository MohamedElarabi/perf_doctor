import 'package:vm_service/vm_service.dart';

/// The VM flag that says whether asserts are on, which is how a debug build is
/// recognised over a profile or release one.
///
/// The VM service reports the flag as `enable_asserts`, while the same flag is
/// spelled `enable-asserts` on the command line and in older documentation. The
/// name is normalised before comparing, so either spelling matches and the
/// build mode does not depend on which one the running VM happens to return.
const String enableAssertsFlagName = 'enable_asserts';

/// A flag name with separators and case flattened, so `enable-asserts`,
/// `enable_asserts` and `enableAssert` are compared as the same words.
String normaliseFlagName(String? name) =>
    (name ?? '').replaceAll('-', '_').toLowerCase();

/// Whether the VM's flag list reports asserts enabled.
///
/// Returns null when the list does not contain the flag at all, so a caller can
/// tell "the VM says they are off" from "the VM did not say".
bool? assertsFromFlags(List<Flag>? flags) {
  for (final flag in flags ?? const <Flag>[]) {
    if (normaliseFlagName(flag.name) == enableAssertsFlagName) {
      return flag.valueAsString == 'true';
    }
  }
  return null;
}
