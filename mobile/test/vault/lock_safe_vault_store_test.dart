import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/features/sync/kemlock_host_factory.dart' show VaultKmValues;
import 'package:kemlock/vault/lock_safe_vault_store.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock/vault/vault_store.dart';

import '../fakes/fake_unlock_keys.dart';
import 'fast_kdf.dart';

void main() {
  const held = 'backmycodes_test_value';
  late LockSafeVaultStore store;

  /// Runs while a key is derived, as a lock in the middle of a change does.
  void Function()? duringDerivation;

  setUp(() {
    duringDerivation = null;
    final storage = KeyValueStore.memory();
    store = LockSafeVaultStore(
      storage,
      VaultRegistry(storage),
      deriveKey: (password, salt) {
        duringDerivation?.call();
        return fastKdf(password, salt);
      },
      unlockKeys: FakeUnlockKeys(),
    );
  });

  test('a lock while the new password is derived leaves the vault’s own key under it', () async {
    final session = await store.setupVault('first password');
    await store.saveEncryptedValue(held, 'kept', session);
    final key = Uint8List.fromList(session.secretKey);
    duringDerivation = session.wipe;

    await store.changePassword(session, 'second password');
    duringDerivation = null;

    final opened = await store.unlockVault('second password');
    expect(opened.secretKey, key);
    expect(await store.loadEncryptedValue(held, opened), 'kept');
  });

  test('nothing is sealed or wrapped with a key a lock already wiped', () async {
    final session = await store.setupVault('first password');
    await store.saveEncryptedValue(held, 'kept', session);
    session.wipe();

    await expectLater(store.saveEncryptedValue(held, 'written over', session), throwsA(isA<SessionWipedError>()));
    await expectLater(store.changePassword(session, 'second password'), throwsA(isA<SessionWipedError>()));
    await expectLater(store.enableBiometricUnlock(session, 'Turn it on'), throwsA(isA<SessionWipedError>()));

    final opened = await store.unlockVault('first password');
    expect(await store.loadEncryptedValue(held, opened), 'kept');
    expect(store.hasBiometricUnlock(), isFalse);
  });

  test('no Recovery Kit is wrapped around a key a lock already wiped', () async {
    final session = await store.setupVault('first password');
    session.wipe();

    final kit = RecoveryKey(kitId: 'KIT01', key: Uint8List(32), threshold: 2, shares: 3, createdAt: '2026-01-01T00:00:00.000Z');
    await expectLater(store.setRecoveryKey(session, kit), throwsA(isA<SessionWipedError>()));
  });

  test('a sync value is not removed once its session was wiped', () async {
    final session = await store.setupVault('first password');
    await store.saveEncryptedValue(held, 'kept', session);
    final values = VaultKmValues(store, session);
    session.wipe();

    values.remove(held);

    expect(await store.loadEncryptedValue(held, await store.unlockVault('first password')), 'kept');
  });

  test('a save that waited for a replacement the lock stopped is still sealed with the vault’s key', () async {
    final session = await store.setupVault('first password');
    Future<void>? waiting;
    duringDerivation = () {
      duringDerivation = null;
      waiting = store.saveEncryptedValue(held, 'kept', session);
      session.wipe();
    };

    await expectLater(store.replaceKeyPair(session, 'first password'), throwsStateError);
    await waiting;

    expect(await store.loadEncryptedValue(held, await store.unlockVault('first password')), 'kept');
  });

  test('forgets what a replaced key left for old saves once the saves under way ended', () async {
    final session = await store.setupVault('first password');
    Future<void>? waiting;
    Future<void>? forgotten;
    duringDerivation = () {
      duringDerivation = null;
      waiting = store.saveEncryptedValue(held, 'kept', session);
      forgotten = store.clearSuccessorsOnceSaved();
    };

    final next = await store.replaceKeyPair(session, 'first password');
    await waiting;
    await forgotten;
    session.wipe();

    await expectLater(store.saveEncryptedValue(held, 'late', session), throwsA(isA<SessionWipedError>()));
    expect(await store.loadEncryptedValue(held, next), 'kept');
  });
}
