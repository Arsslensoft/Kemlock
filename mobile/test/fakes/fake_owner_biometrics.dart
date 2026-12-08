import 'package:kemlock/platform/owner_biometrics.dart';
import 'package:kemlock/platform/unlock_keys_interface.dart';

/// Stands in for the strong, hardware-bound prompt the owner check shows: answers as the test says and keeps the reason of
/// every prompt.
///
/// ```dart
/// final owner = FakeOwnerBiometrics();
/// owner.passes = false;              // the person cancels
/// owner.error = const UnlockKeyInvalidated(); // the prompt can't run: the password is asked
/// expect(owner.prompts, ['Confirm it’s you']);
/// ```
class FakeOwnerBiometrics implements OwnerBiometrics {
  /// Whether the person passes the next prompts; false as if they cancelled.
  bool passes = true;

  /// Thrown by the next prompts instead of answering, when set.
  UnlockKeyError? error;

  /// The reasons of every prompt shown, in order.
  final List<String> prompts = [];

  @override
  Future<bool> confirm(String reason) async {
    prompts.add(reason);
    if (error case final error?) throw error;
    return passes;
  }
}
