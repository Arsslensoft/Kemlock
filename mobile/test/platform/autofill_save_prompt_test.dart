// What only Android can refuse, checked in the source: a JVM unit test has no SaveInfo to build.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final service = File('android/app/src/main/kotlin/com/arsslensoft/klavidor/autofill/KemlockAutofillService.kt').readAsStringSync();

  test('the save prompt of a login takes the custom description or the plain one, never both', () {
    final start = service.indexOf('private fun saveInfo(');
    final body = service.substring(start, service.indexOf('return builder.build()', start));

    expect(body, contains('builder.setCustomDescription('));
    // The plain one only where there is no custom one (below Android 9): once, in the other branch of the version check
    final version = body.indexOf('Build.VERSION_CODES.P');
    final otherwise = body.indexOf('} else {');
    final plain = body.indexOf('.setDescription(');
    expect(version, isNonNegative);
    expect(otherwise, greaterThan(version));
    expect(plain, greaterThan(otherwise));
    expect(body.lastIndexOf('.setDescription('), plain);
  });

  test('a save prompt Android refuses does not cost the suggestions', () {
    expect(service, contains('optionalPart { saveInfo('));
    expect(service, contains('optionalPart { formSaveInfo('));
  });
}
