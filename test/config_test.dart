import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:perf_doctor/perf_doctor.dart';
import 'package:test/test.dart';

Directory _project({required bool stripSymbols}) {
  final dir = Directory.systemTemp.createTempSync('perf_doctor_cfg');
  Directory(p.join(dir.path, 'android', 'app')).createSync(recursive: true);
  File(p.join(dir.path, 'android', 'app', 'build.gradle')).writeAsStringSync('''
android {
    buildTypes {
        release {
            signingConfig = signingConfigs.debug
        }
    }
}
''');
  Directory(p.join(dir.path, 'ios', 'Runner.xcodeproj'))
      .createSync(recursive: true);
  File(p.join(dir.path, 'ios', 'Runner.xcodeproj', 'project.pbxproj'))
      .writeAsStringSync('''
{
	objects = {
		A = {
			isa = XCBuildConfiguration;
			buildSettings = {
				PRODUCT_NAME = "\$(TARGET_NAME)";
${stripSymbols ? '\t\t\t\tDEPLOYMENT_POSTPROCESSING = YES;\n\t\t\t\tSTRIP_INSTALLED_PRODUCT = YES;\n' : ''}			};
			name = Release;
		};
	};
}
''');
  return dir;
}

void main() {
  test('finds the missing Android release settings and prepares the change',
      () {
    final dir = _project(stripSymbols: true);
    final result = analyzeConfig(dir.path);
    expect(result.issues.map((i) => i.rule.code), contains('BUILD001'));
    final gradle =
        result.changes.firstWhere((c) => c.path.endsWith('build.gradle'));
    expect(gradle.after, contains('minifyEnabled true'));
    expect(gradle.after, contains('shrinkResources true'));
    dir.deleteSync(recursive: true);
  });

  test('reports missing iOS symbol stripping but never edits the Xcode project',
      () {
    final dir = _project(stripSymbols: false);
    final result = analyzeConfig(dir.path);
    expect(result.issues.map((i) => i.rule.code), contains('BUILD006'));
    expect(
        result.changes.any((c) => c.path.endsWith('project.pbxproj')), isFalse);
    dir.deleteSync(recursive: true);
  });

  test('stays quiet when the iOS settings are already there', () {
    final dir = _project(stripSymbols: true);
    final result = analyzeConfig(dir.path);
    expect(result.issues.map((i) => i.rule.code), isNot(contains('BUILD006')));
    dir.deleteSync(recursive: true);
  });
}
