// An item of a space that is gone is not stuck: once the server has listed the account's spaces, one that is neither listed
// nor on record in the vault is the person's own again. Until then it stays read-only.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/features/spaces/hidden_passwords.dart';
import 'package:kemlock/features/spaces/km_server_spaces.dart' show kmSpaceCacheKey;
import 'package:kemlock/features/spaces/space_types.dart';
import 'package:kemlock/features/sync/kemlock/km_cache.dart';
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock/vault/vault_providers.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock/vault/vault_store.dart';

import '../../fakes/fake_unlock_keys.dart';
import '../../vault/fast_kdf.dart';
import 'chain_kit.dart';

void main() {
  final space = uuid(0x5a);
  final card = PaymentCard(id: 'c1', name: 'Shared', spaceId: space, addedAt: 0);
  late MessageCatalog catalog;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    catalog = await MessageCatalog.load();
  });

  test('refuses until the list was read, and while it names the space or the vault keeps a record of it', () {
    // No list read yet
    expect(const HiddenPasswords({}, {}, null, {}).refusesWrite(card), isTrue);
    // Listed
    expect(HiddenPasswords(const {}, const {}, {space}, const {}).refusesWrite(card), isTrue);
    // Not listed, but on record in the vault, as a WebDAV space that moved is
    expect(HiddenPasswords(const {}, const {}, const {}, {space}).refusesWrite(card), isTrue);
    // Listed once without it
    expect(const HiddenPasswords({}, {}, {}, {}).refusesWrite(card), isFalse);
    expect(const HiddenPasswords({}, {}, {}, {}).spaceGone(space), isTrue);
    // The settings aren't read: nothing is known of the vault's own records
    expect(const HiddenPasswords({}, null, {}, null).refusesWrite(card), isTrue);
  });

  test('keeps the list with the settings, so it still holds offline after the next unlock', () async {
    final store = KeyValueStore.memory();
    final vaults = VaultRegistry(store);
    final vaultStore = VaultStore(store, vaults, deriveKey: fastKdf);
    final container = ProviderContainer(
      overrides: [
        keyValueStoreProvider.overrideWithValue(store),
        messageCatalogProvider.overrideWithValue(catalog),
        vaultRegistryProvider.overrideWithValue(vaults),
        vaultStoreProvider.overrideWithValue(vaultStore),
        FakeUnlockKeys(available: false).asOverride,
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(vaultControllerProvider.notifier);
    final sync = container.read(syncProvider.notifier);
    final session = await vaultStore.setupVault('pw');
    await controller.open(session);
    await sync.load(session);
    // An id the server holds as the space's: only a UUID is, any other has an item id of its own for each owner
    final shared = card.copyWith(id: uuid(0xc1));
    await controller.addCard(shared);
    Future<bool> rename(String name) => controller.updateCard(container.read(vaultControllerProvider).cards.single.copyWith(name: name));
    bool refused() => container.read(hiddenPasswordsProvider).refusesWrite(shared);

    expect(await rename('Never read'), isFalse);

    await sync.keepListedSpaces([space], session);
    final alice = Person(1);
    final bob = Person(2);
    final chain = ChainBuilder(space)
      ..create(alice, collection: uuid(0xe0))
      ..invite(alice, bob, grants: {uuid(0xe0): CollectionPermission.view})
      ..confirm(alice, bob);
    container.read(hiddenPasswordsProvider.notifier).report(space, bob.id, chain.state);
    expect(await rename('Still in it'), isFalse);

    // Removed while the app runs: what the chain said before no longer holds the item
    await sync.keepListedSpaces(const [], session);
    expect(refused(), isFalse);

    // Nothing is asked of the server from here on
    sync.unload();
    expect(refused(), isTrue);
    await sync.load(session);
    expect(await rename('Mine again'), isTrue);
    expect(await controller.moveToJustMe(container.read(vaultControllerProvider).cards.single), isTrue);
    expect(container.read(vaultControllerProvider).cards.single.spaceId, isNull);
    expect(container.read(vaultControllerProvider).cards.single.id, isNot(shared.id), reason: 'the server holds the old id as the space’s');

    // What names the item taken home follows it
    await controller.saveEntries([
      OtpAccount(id: uuid(0xa1), issuer: 'Shop', label: 'me', secret: 'JBSWY3DPEHPK3PXP', spaceId: space, addedAt: 0),
      Login(id: 'l1', name: 'Shop', accountId: uuid(0xa1), addedAt: 0),
    ]);
    expect(await controller.moveToJustMe(container.read(vaultControllerProvider).accounts.single), isTrue);
    final code = container.read(vaultControllerProvider).accounts.single;
    expect((code.spaceId, code.id == uuid(0xa1)), (null, false));
    expect(container.read(vaultControllerProvider).logins.single.accountId, code.id);
  });

  test('what never reached a space stays on the phone as the person’s own, also once its cache is dropped', () async {
    final store = KeyValueStore.memory();
    final vaults = VaultRegistry(store);
    final vaultStore = VaultStore(store, vaults, deriveKey: fastKdf);
    final container = ProviderContainer(
      overrides: [
        keyValueStoreProvider.overrideWithValue(store),
        messageCatalogProvider.overrideWithValue(catalog),
        vaultRegistryProvider.overrideWithValue(vaults),
        vaultStoreProvider.overrideWithValue(vaultStore),
        FakeUnlockKeys(available: false).asOverride,
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(vaultControllerProvider.notifier);
    final sync = container.read(syncProvider.notifier);
    final session = await vaultStore.setupVault('pw');
    await controller.open(session);
    await sync.load(session);
    await controller.addCard(card);
    await controller.addCard(PaymentCard(id: 'c2', name: 'Never sent', spaceId: space, addedAt: 0));
    await vaultStore.saveEncryptedValue(
      kmSpaceCacheKey(space),
      KmCache(
        items: {uuid(0x11): const KmCachedItem(revision: 1, kind: 'card', keyVersion: 1, hash: 'h', entryId: 'c1')},
      ).toJson(),
      session,
    );
    // A run puts in `known` what it could not write too
    await sync.saveScopeStates({
      space: const ScopeState(
        known: ['c1', 'c2'],
        lastSyncAt: 5,
        extra: {
          'unsentFiles': ['f1'],
        },
      ),
    }, session);

    await sync.restartScope(space, session);
    await sync.restartScope(space, session);

    expect(await sync.sentToSpace(space, session), {'c1'});
    final kept = (await sync.loadScopeStates(session))[space];
    expect(kept?.known, isEmpty);
    expect(kept?.extra['unsentFiles'], ['f1']);
    expect(await controller.keepAtHome(space, {'c2'}), isTrue);
    final cards = {for (final held in container.read(vaultControllerProvider).cards) held.id: held.spaceId};
    expect(cards, {'c1': space, 'c2': null});
  });
}
