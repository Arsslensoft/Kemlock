import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/features/sync/kemlock/km_trust.dart';
import 'package:kemlock/features/sync/kemlock_flow.dart' show kmDeviceKeyTag;
import 'package:kemlock/platform/device_keys.dart';
import 'package:kemlock/platform/push.dart';
import 'package:kemlock/vault/lock_safe_vault_store.dart';
import 'package:kemlock/vault/vault_deletion.dart';
import 'package:kemlock/vault/vault_registry.dart';

import '../fakes/fake_credential_exchange.dart';
import '../fakes/fake_device_keys.dart';
import '../fakes/fake_push_tokens.dart';
import '../helpers/app_harness.dart';
import 'fast_kdf.dart';

void main() {
  test('finishes at launch a deletion the app was killed in the middle of', () {
    // The config went before the kill, the entries did not
    final store = KeyValueStore.memory({keyDeletingVault: '$mainVault|acc', 'backmycodes_data': 'sealed', 'backmycodes_locale': 'fr'});

    expect(finishCutShortDelete(store, VaultRegistry(store)), (id: mainVault, accountId: 'acc'));

    expect(store.getItem('backmycodes_data'), isNull);
    expect(store.getItem('backmycodes_locale'), 'fr', reason: 'the phone’s own settings stay');
    // The mark stays for what is removed beside the storage
    expect(store.getItem(keyDeletingVault), isNotNull);
    endVaultDeletion(store, mainVault);
    expect(finishCutShortDelete(store, VaultRegistry(store)), isNull);
  });

  test('leaves no mark behind a deletion that finished, and keeps the other vault', () {
    final store = KeyValueStore.memory({'backmycodes_data': 'first', 'backmycodes_data::0a0b0c0d0e0f': 'other'});

    removeVaultMarked(store, VaultRegistry(store), mainVault);
    expect(store.getItem(keyDeletingVault), startsWith('$mainVault|'));
    // Another deletion's end leaves this one's mark
    endVaultDeletion(store, '0a0b0c0d0e0f');
    expect(store.getItem(keyDeletingVault), startsWith('$mainVault|'));
    endVaultDeletion(store, mainVault);

    expect(store.getItem('backmycodes_data'), isNull);
    expect(store.getItem('backmycodes_data::0a0b0c0d0e0f'), 'other');
    expect(store.getItem(keyDeletingVault), isNull);
  });

  test('a vault made while the mark is still there is not removed at the next launch', () async {
    final store = KeyValueStore.memory({'backmycodes_vault_config': '{"publicKey":"old"}'});
    final vaults = VaultRegistry(store);
    // The storage went, and the app was killed before what is beside it did: the mark stayed
    removeVaultMarked(store, vaults, mainVault, accountId: 'acc');
    expect(store.getItem(keyDeletingVault), '$mainVault|acc|old');

    await LockSafeVaultStore(store, vaults, deriveKey: fastKdf).setupVault('pw');

    expect(store.getItem(keyDeletingVault), isNull);
    expect(finishCutShortDelete(store, vaults), isNull);
    expect(store.getItem('backmycodes_vault_config'), isNotNull);
  });

  test('a mark removes only the vault it was made for, not a later one under the same id', () {
    final store = KeyValueStore.memory({
      keyDeletingVault: '$mainVault|acc|old',
      'backmycodes_vault_config': '{"publicKey":"new"}',
      'backmycodes_data': 'sealed',
    });

    expect(finishCutShortDelete(store, VaultRegistry(store)), isNull);

    expect(store.getItem('backmycodes_data'), 'sealed');
    expect(store.getItem('backmycodes_vault_config'), isNotNull);
    expect(store.getItem(keyDeletingVault), isNull);
  });

  test('a vault still stored when the app was killed, the one marked, is removed', () {
    final store = KeyValueStore.memory({keyDeletingVault: '$mainVault||old', 'backmycodes_vault_config': '{"publicKey":"old"}'});

    expect(finishCutShortDelete(store, VaultRegistry(store)), (id: mainVault, accountId: null));

    expect(store.getItem('backmycodes_vault_config'), isNull);
  });

  test('the launch finishes a deletion that was cut short', () {
    expect(File('lib/main.dart').readAsStringSync(), contains('.finishCutShortDeletion()'));
  });

  testWidgets('a deletion cut short is finished beside the storage too, both trusted-device keys included', (tester) async {
    final keys = FakeDeviceKeys();
    final app = TestApp();
    await tester.runAsync(() => app.createVault('pw'));
    const gone = '0a0b0c0d0e0f';
    app.store.setItem(keyDeletingVault, '$gone|00000000-0000-4000-8000-000000000001');
    app.attachments.files[gone] = {};
    await app.pump(tester, overrides: [deviceKeysProvider.overrideWithValue(keys)]);

    app.controller.finishCutShortDeletion();
    await tester.pumpAndSettle();

    final trust = kmTrustTags(kmTrustTag(gone, '00000000-0000-4000-8000-000000000001'));
    expect(keys.calls, containsAll([for (final tag in trust) 'delete $tag', 'delete ${kmDeviceKeyTag(gone)}']));
    expect(app.unlockKeys.calls, contains('delete $gone'));
    expect(app.autofill.calls, contains('remove $gone'));
    expect(app.attachments.files, isNot(contains(gone)));
    expect(app.store.getItem(keyDeletingVault), isNull);
  });

  testWidgets('a hardware key that will not be deleted leaves no vault behind, and the next launch tries again', (tester) async {
    final keys = FakeDeviceKeys();
    final app = TestApp();
    await tester.runAsync(() => app.createVault('pw'));
    await app.pump(
      tester,
      overrides: [
        deviceKeysProvider.overrideWithValue(keys),
        pushTokensProvider.overrideWithValue(FakePushTokens.apns()),
        FakeCredentialExport().asOverride,
      ],
    );
    keys.failNext = DeviceKeyProblem.failed;

    app.vaultStore.wipeVault();
    app.controller.wiped();
    await tester.pumpAndSettle();

    expect(app.vaultStore.isVaultSetup(), isFalse);
    expect(app.autofill.calls, contains('removeAll'));
    expect(app.store.getItem(keyErasingBeside), isNotNull);

    keys.calls.clear();
    app.controller.finishCutShortErase();
    await tester.pumpAndSettle();

    expect(keys.calls, contains('deleteAll'));
    expect(app.store.getItem(keyErasingBeside), isNull);
  });

  test('the launch finishes an erase left unfinished', () {
    expect(File('lib/main.dart').readAsStringSync(), contains('.finishCutShortErase();'));
  });
}
