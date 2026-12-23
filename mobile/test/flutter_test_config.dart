// Runs around every test file under test/.
import 'dart:async';

import 'package:kemlock_core/crypto/background.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  // Core seals large values in another isolate, which never answers under a widget test's fake time
  runInBackgroundHere = true;
  await testMain();
}
