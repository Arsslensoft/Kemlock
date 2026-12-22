import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';

/// The message id of what this phone's biometrics are called: Face ID or Touch ID, whichever an iPhone or iPad has, both when it
/// doesn't say (none are set up), and Android's own words.
final biometricLabelProvider = FutureProvider<String>((ref) async {
  if (defaultTargetPlatform != TargetPlatform.iOS) return androidBiometricLabel;
  try {
    return iosBiometricLabel(await LocalAuthentication().getAvailableBiometrics());
  } on LocalAuthException {
    return iosEitherBiometricLabel;
  } on PlatformException {
    return iosEitherBiometricLabel;
  } on MissingPluginException {
    return iosEitherBiometricLabel;
  }
});

const androidBiometricLabel = 'enableBiometric.platform.android.label';
const iosEitherBiometricLabel = 'enableBiometric.platform.ios.label';

/// What an iPhone or iPad with the biometrics [available] calls them.
String iosBiometricLabel(List<BiometricType> available) => switch (available) {
  _ when available.contains(BiometricType.face) => 'enableBiometric.platform.ios.face',
  _ when available.contains(BiometricType.fingerprint) => 'enableBiometric.platform.ios.touch',
  _ => iosEitherBiometricLabel,
};

/// The label before the phone has answered.
String get defaultBiometricLabel => defaultTargetPlatform == TargetPlatform.iOS ? iosEitherBiometricLabel : androidBiometricLabel;
