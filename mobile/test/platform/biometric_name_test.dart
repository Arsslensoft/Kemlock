import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/platform/biometric_name.dart';
import 'package:local_auth/local_auth.dart';

import '../helpers/test_app.dart';

void main() {
  test('an iPhone’s biometrics are called by the name of the one it has', () {
    expect(t(iosBiometricLabel([BiometricType.face])), 'Face ID');
    expect(t(iosBiometricLabel([BiometricType.fingerprint])), 'Touch ID');
    expect(t(iosBiometricLabel([])), 'Face ID / Touch ID');
  });
}
