import 'dart:io';

import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/core/storage/preferences_interface.dart';
import 'package:kemlock/features/sync/kemlock/km_trust.dart';
import 'package:kemlock/features/sync/kemlock_flow.dart' show kmDeviceKeyTag;
import 'package:kemlock/platform/credential_exchange.dart';
import 'package:kemlock/platform/device_keys.dart';
import 'package:kemlock/platform/push.dart';
import 'package:kemlock/vault/lock_safe_vault_store.dart';
import 'package:kemlock/vault/vault_deletion.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock/vault/vault_store.dart';

import '../fakes/fake_credential_exchange.dart';
import '../fakes/fake_device_keys.dart';
import '../fakes/fake_push_tokens.dart';
import '../fakes/fake_shared_items.dart';
import '../helpers/app_harness.dart';
import '../helpers/test_app.dart';
import 'fast_kdf.dart';

/// A phone whose storage refuses to remove a vault's config, while [refuses].
class _RefusingPreferences extends MemoryPreferences {
  var refuses = false;

  @override
  Future<void> remove(String key) async {
    if (refuses && key.startsWith(keyConfig)) throw const FileSystemException('refused');
    await super.remove(key);
  }
}

/// The app's own vault store, which marks what an erase removes.
VaultStore _appStore(TestApp app) => LockSafeVaultStore(app.store, app.vaults, deriveKey: fastKdf, unlockKeys: app.unlockKeys);

/// Every part an erase or a deletion removes from that the app harness doesn't fake. One left on its channel never answers in
/// a widget test's fake time, so the removal never ends and nothing is said of what it left.
List<Override> get _phone => [
  pushTokensProvider.overrideWithValue(FakePushTokens.apns()),
  FakeCredentialExport().asOverride,
  deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
  ...nothingShared(),
];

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
        ...nothingShared(),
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

  testWidgets('an erase and a deletion on an iPhone, which has no export list, leave no mark', (tester) async {
    final export = FakeCredentialExport()..clearProblem = CredentialExportProblem.unavailable;
    final app = TestApp();
    await tester.runAsync(() => app.createVault('pw'));
    await app.pump(
      tester,
      overrides: [
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        pushTokensProvider.overrideWithValue(FakePushTokens.apns()),
        export.asOverride,
        ...nothingShared(),
      ],
    );

    app.vaultStore.wipeVault();
    app.controller.wiped();
    await tester.pumpAndSettle();

    expect(export.cleared, isPositive);
    expect(app.store.getItem(keyErasingBeside), isNull);

    await tester.runAsync(() => app.createVault('pw'));
    final before = export.cleared;
    app.controller.deleteVault();
    await tester.pumpAndSettle();

    expect(export.cleared, greaterThan(before));
    expect(app.store.getItem(keyDeletingVault), isNull);
  });

  test('the launch finishes an erase left unfinished', () {
    expect(File('lib/main.dart').readAsStringSync(), contains('.finishCutShortErase();'));
  });

  test('the mark for what is beside the storage is written before the erase takes its own away', () async {
    final phone = MemoryPreferences({'backmycodes_vault_config': '{"publicKey":"old"}', 'backmycodes_data': 'sealed'});
    final store = await KeyValueStore.open(phone);

    LockSafeVaultStore(store, VaultRegistry(store), deriveKey: fastKdf).wipeVault();
    await store.flush();

    final marked = phone.log.indexWhere((line) => line.startsWith('set $keyErasingBeside='));
    expect(marked, isNonNegative);
    expect(marked, lessThan(phone.log.indexOf('remove $keyErasing')));
    expect(vaultsLeft(store).map((vault) => (vault.id, vault.publicKey)), [(mainVault, 'old')]);
  });

  testWidgets('an erase the storage refuses keeps the mark, setup says so, and the next launch removes the vault', (tester) async {
    final phone = _RefusingPreferences();
    final app = TestApp(store: await KeyValueStore.open(phone), vaultStoreFactory: _appStore);
    await tester.runAsync(() => app.createVault('pw'));
    await app.pump(tester, overrides: _phone);
    phone.refuses = true;

    app.vaultStore.wipeVault();
    app.controller.wiped();
    await tester.pumpAndSettle();

    expect(phone.values, contains(keyConfig), reason: 'the vault is still on the phone');
    expect(vaultsLeft(app.store).map((vault) => vault.id), [mainVault]);
    expect(find.text(t('setup.leftBehind')), findsOneWidget);

    // The app starts again, and reads what the phone holds
    phone.refuses = false;
    final next = TestApp(store: await KeyValueStore.open(phone), vaultStoreFactory: _appStore);
    await next.pump(tester, overrides: _phone);
    next.controller.finishCutShortErase();
    await tester.pumpAndSettle();

    expect(phone.values, isNot(contains(keyConfig)));
    expect(next.store.getItem(keyErasingBeside), isNull);
  });

  testWidgets('a new vault keeps the mark while something of an erased one is left, and takes another id', (tester) async {
    final app = TestApp(vaultStoreFactory: _appStore);
    await tester.runAsync(() => app.createVault('pw'));
    await app.pump(tester, overrides: _phone);
    app.autofill.refusesRemoval = true;
    app.vaultStore.wipeVault();
    app.controller.wiped();
    await tester.pumpAndSettle();

    final finishing = app.controller.finishRemovalsBeforeSetup();
    await tester.pumpAndSettle();
    final fresh = (await finishing)!;
    expect(fresh, isNot(mainVault));
    await tester.runAsync(() => app.vaultStore.setupVault('new password', id: fresh));
    app.vaults.setListed(fresh, true);
    expect(vaultsLeft(app.store).map((vault) => vault.id), [mainVault]);

    // A later launch goes on, vault by vault, so nothing of the new vault is touched
    app.autofill.refusesRemoval = false;
    app.autofill.calls.clear();
    app.controller.finishCutShortErase();
    await tester.pumpAndSettle();

    expect(app.autofill.calls, ['remove $mainVault']);
    expect(app.store.getItem(keyErasingBeside), isNull);
  });

  testWidgets('deleting the last vault says on setup that something stayed, and the mark stays', (tester) async {
    final app = TestApp();
    await tester.runAsync(() => app.createVault('pw'));
    await app.pump(tester, overrides: _phone);
    await app.unlock(tester, 'pw');
    app.autofill.refusesRemoval = true;

    app.controller.deleteVault();
    await tester.pumpAndSettle();

    expect(app.store.getItem(keyDeletingVault), isNotNull);
    expect(find.text(t('setup.leftBehind')), findsOneWidget);
  });
}
