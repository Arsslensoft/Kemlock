import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/vault/lock_safe_vault_store.dart';
import 'package:kemlock/vault/vault_store.dart';

import '../helpers/app_harness.dart';
import 'fast_kdf.dart';

/// An open vault on the app's own store.
Future<TestApp> _open(WidgetTester tester) async {
  final app = TestApp(
    vaultStoreFactory: (app) => LockSafeVaultStore(app.store, app.vaults, deriveKey: fastKdf, unlockKeys: app.unlockKeys),
  );
  await tester.runAsync(() => app.createVault('pw'));
  await app.pump(tester);
  await app.unlock(tester, 'pw');
  return app;
}

void main() {
  testWidgets('a lock forgets what a replaced key left for saves given the old session', (tester) async {
    final app = await _open(tester);
    final old = app.state.session!;
    final replacing = app.controller.replaceKey('pw');
    await tester.pumpAndSettle();
    await replacing;
    // While the vault stays open, a save that was given the old session still lands
    await app.vaultStore.saveEncryptedValue('backmycodes_test_value', 1, old);

    app.controller.lock();
    await tester.pumpAndSettle();

    await expectLater(app.vaultStore.saveEncryptedValue('backmycodes_test_value', 2, old), throwsA(isA<SessionWipedError>()));
  });

  testWidgets('a new key that arrives after the lock is overwritten', (tester) async {
    final app = await _open(tester);
    final next = VaultSession(publicKey: Uint8List(4), secretKey: Uint8List.fromList([1, 2, 3]), authenticated: true);

    app.controller.lock();
    await app.controller.keyReplaced(next);

    expect(sessionWiped(next), isTrue);
  });
}
