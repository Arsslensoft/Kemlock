// A member who may only view a shared space: a change to one of its items would stay on their phone, so it isn't made.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/core/toasts.dart';
import 'package:kemlock/features/spaces/hidden_passwords.dart';
import 'package:kemlock/features/spaces/space_types.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock/vault/vault_providers.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock/vault/vault_store.dart';
import 'package:kemlock_core/models/trash.dart';

import '../fakes/fake_unlock_keys.dart';
import '../features/spaces/chain_kit.dart';
import 'fast_kdf.dart';

void main() {
  late MessageCatalog catalog;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    catalog = await MessageCatalog.load();
  });

  test('keeps an item of a space the account may only view as it is, and says so', () async {
    final space = uuid(0x5a);
    final everyone = uuid(0xe0);
    final alice = Person(1);
    final bob = Person(2);
    final chain = ChainBuilder(space)
      ..create(alice, collection: everyone)
      ..invite(alice, bob, grants: {everyone: CollectionPermission.view})
      ..confirm(alice, bob);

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
    VaultState state() => container.read(vaultControllerProvider);
    final session = await vaultStore.setupVault('pw');
    await controller.open(session);
    await container.read(syncProvider.notifier).load(session);
    final card = PaymentCard(id: 'c1', name: 'Shared', spaceId: space, addedAt: 0);
    await controller.addCard(card);
    container.read(hiddenPasswordsProvider.notifier).report(space, bob.id, chain.state, collections: {'c1': everyone});

    expect(await controller.updateCard(state().cards.single.copyWith(name: 'Changed')), isFalse);
    await controller.deleteCard(state().cards.single);

    expect(state().cards.single.name, 'Shared');
    expect(state().cards.single.isTrashed, isFalse);
    expect(container.read(toastsProvider)?.message, catalog.of(AppLocale.en).t('space.item.readOnly'));
  });
}
