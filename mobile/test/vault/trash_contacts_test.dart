// Lists of backup codes and contacts in the Trash: a merge of duplicates moves its copies there, so the Trash page lists them,
// restores them and deletes them like every other kind.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/core/toasts.dart';
import 'package:kemlock/crypto/bytes.dart';
import 'package:kemlock/features/backup/backup_status.dart';
import 'package:kemlock/features/export/space_export.dart';
import 'package:kemlock/features/trash/trash_items.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/models/backup_service.dart';
import 'package:kemlock/models/contact.dart';
import 'package:kemlock/vault/biometrics.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock/vault/vault_providers.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock/vault/vault_store.dart';
import 'package:kemlock_core/models/trash.dart';

import '../fakes/fake_unlock_keys.dart';
import 'fast_kdf.dart';

class _NoBiometrics implements Biometrics {
  @override
  Future<bool> isAvailable() async => false;

  @override
  Future<bool> authenticate(String reason) async => false;
}

const _codes = BackupService(id: 'b1', serviceName: 'GitLab', codes: [], addedAt: 1);
const _grace = Contact(id: 'c1', name: 'Grace', source: ContactSource.manual, email: ' Grace@Example.org ', addedAt: 1);

void main() {
  late MessageCatalog catalog;
  late KeyValueStore store;
  late VaultRegistry vaults;
  late VaultStore vaultStore;
  late ProviderContainer container;
  var now = DateTime.utc(2026, 12, 7, 12);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    catalog = await MessageCatalog.load();
  });

  setUp(() {
    store = KeyValueStore.memory();
    vaults = VaultRegistry(store);
    vaultStore = VaultStore(store, vaults, deriveKey: fastKdf);
    now = DateTime.utc(2026, 12, 7, 12);
    container = ProviderContainer(
      overrides: [
        keyValueStoreProvider.overrideWithValue(store),
        messageCatalogProvider.overrideWithValue(catalog),
        vaultRegistryProvider.overrideWithValue(vaults),
        vaultStoreProvider.overrideWithValue(vaultStore),
        biometricsProvider.overrideWithValue(_NoBiometrics()),
        FakeUnlockKeys(available: false).asOverride,
        clockProvider.overrideWithValue(() => now),
      ],
    );
    addTearDown(container.dispose);
  });

  VaultController controller() => container.read(vaultControllerProvider.notifier);
  VaultState state() => container.read(vaultControllerProvider);
  String t(String id, [Map<String, Object?> args = const {}]) => catalog.of(AppLocale.en).t(id, args);
  int ms() => now.millisecondsSinceEpoch;

  Future<void> open({List<BackupService> services = const [], List<Contact> contacts = const []}) async {
    final session = await vaultStore.setupVault('pw');
    await vaultStore.saveBackupServices(services, session);
    await vaultStore.saveContacts(contacts, session);
    await controller().open(session);
    await pumpEventQueue();
  }

  Future<void> openBothTrashed() => open(services: [_codes.movedToTrash(ms())], contacts: [_grace.movedToTrash(ms())]);

  test('both kinds are listed and counted, restored, and deleted for good', () async {
    await openBothTrashed();

    expect(state().trashCount, 2);
    expect(trashItemsOf(state()).map((item) => (item.id, item.name, item.kindId)), [
      ('b1', 'GitLab', 'trash.kind.backupCodes'),
      ('c1', 'Grace', 'trash.kind.contact'),
    ]);

    expect(await controller().restoreFromTrash(['b1']), isTrue);
    expect(state().backupServices.single.id, 'b1');
    expect(await controller().deleteForever(['c1']), isTrue);
    expect(state().allContacts, isEmpty);
    expect(state().trashCount, 0);
  });

  test('Empty Trash deletes both', () async {
    await openBothTrashed();

    expect(await controller().emptyTrash(), isTrue);

    expect(state().allBackupServices, isEmpty);
    expect(state().allContacts, isEmpty);
  });

  test('the clean-up after 30 days deletes both', () async {
    await openBothTrashed();

    now = now.add(const Duration(days: 29));
    await controller().purgeTrash();
    expect(state().trashCount, 2);

    now = now.add(const Duration(days: 2));
    await controller().purgeTrash();

    expect(state().allBackupServices, isEmpty);
    expect(state().allContacts, isEmpty);
  });

  test('a trashed one is in no export, no backup reminder and no list an item is picked from', () async {
    await openBothTrashed();

    expect(ExportableVault.of(state(), container.read(spaceExportRuleProvider)).backupServices, isEmpty);
    expect(state().backupServices, isEmpty);
    expect(state().contacts, isEmpty);
    expect(addedTimes(state()), isEmpty);
    expect(state().liveLists.backupServices, isEmpty);
    expect(state().liveLists.contacts, isEmpty);
  });

  test('a contact whose person was saved again stays in the Trash', () async {
    const again = Contact(id: 'c2', name: 'Grace Hopper', source: ContactSource.manual, email: 'grace@example.org', addedAt: 2);
    await open(contacts: [_grace.movedToTrash(ms()), again]);

    expect(await controller().restoreFromTrash(['c1']), isFalse);

    expect(state().contacts.map((contact) => contact.id), ['c2']);
    expect(state().trashCount, 1);
    expect(container.read(toastsProvider)?.message, t('trash.snack.contactHeld', {'name': 'Grace Hopper'}));
  });

  test('a contact with the key of a saved one stays in the Trash', () async {
    final key = b64(File('test/fixtures/keys/gnupg/ed25519.public.gpg').readAsBytesSync());
    final old = Contact(id: 'c1', name: 'Ada', publicKey: key, source: ContactSource.file, addedAt: 1);
    final again = Contact(id: 'c2', name: 'Ada L', publicKey: key, source: ContactSource.file, addedAt: 2);
    await open(contacts: [old.movedToTrash(ms()), again]);

    expect(await controller().restoreFromTrash(['c1']), isFalse);

    expect(state().contacts.map((contact) => contact.id), ['c2']);
  });

  // The sync settings aren't read here, so nothing of a space is the person's to change, as for a member who may only view
  test('a list of backup codes of a space the person may not change is left in the Trash', () async {
    const shared = BackupService(id: 'b2', serviceName: 'Shared', codes: [], spaceId: '5a5a5a5a-5a5a-4a5a-8a5a-5a5a5a5a5a5a', addedAt: 1);
    await open(services: [shared.movedToTrash(ms())]);

    await controller().restoreFromTrash(['b2']);
    await controller().deleteForever(['b2']);
    await controller().emptyTrash();

    expect(state().allBackupServices.single.isTrashed, isTrue);
  });
}
