import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'unlock_keys_interface.dart';

/// A check that whoever holds the open phone is its owner, made by the phone's hardware and not read back from the app: on
/// Android a `BiometricPrompt` with a `CryptoObject`, Class 3 only, that has to unlock a Keystore key made for the one check;
/// on iOS Face ID or Touch ID opening a Keychain item that only the enrolled biometrics open. It is what stands in front of an
/// export of every secret. `local_auth`'s prompt, which the vault's own unlock used to fall back on, can accept Class 2
/// biometrics and returns a bare yes with no key behind it.
abstract interface class OwnerBiometrics {
  /// Shows the prompt with [reason]. True when the person passed it, false when they cancelled it. Throws an
  /// [UnlockKeyError] when it can't run (no Class 3 biometrics, a lockout, biometrics that changed, a build with no native
  /// side): the owner check then asks for the master password instead.
  Future<bool> confirm(String reason);
}

/// [OwnerBiometrics] over the unlock channel, which both platforms answer `confirm` on.
class ChannelOwnerBiometrics implements OwnerBiometrics {
  const ChannelOwnerBiometrics([this.channel = const MethodChannel('com.kemlock.app/unlock')]);

  /// The channel it asks on; a test passes one of its own.
  final MethodChannel channel;

  @override
  Future<bool> confirm(String reason) async {
    try {
      return await channel.invokeMethod<bool>('confirm', {'reason': reason}) ?? false;
    } on MissingPluginException {
      throw const UnlockKeyUnavailable();
    } on PlatformException catch (error) {
      final problem = unlockKeyError(error.code, error.message);
      // The person closing the prompt is a no, not a failure to fall back from
      if (problem is UnlockKeyCancelled) {
        return false;
      }
      throw problem;
    }
  }
}

/// The owner check's strong prompt; tests put a fake in its place.
final ownerBiometricsProvider = Provider<OwnerBiometrics>((ref) => const ChannelOwnerBiometrics());
