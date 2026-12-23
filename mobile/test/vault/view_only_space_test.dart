// A member who may only view a shared space: a change to one of its items would stay on their phone, so it isn't made.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/core/toasts.dart';
import 'package:kemlock/features/spaces/hidden_passwords.dart';
import 'package:kemlock/features/spaces/space_state.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/models/otp_account.dart';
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

  /// An unlocked vault with its sync settings read, which is when a space's rights count.
  Future<(ProviderContainer, VaultController, VaultState Function())> unlocked() async {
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
    return (container, controller, state);
  }

  test('keeps an item of a space the account may only view as it is, and says so', () async {
    final space = uuid(0x5a);
    final everyone = uuid(0xe0);
    final alice = Person(1);
    final bob = Person(2);
    final chain = ChainBuilder(space)
      ..create(alice, collection: everyone)
      ..invite(alice, bob, grants: {everyone: CollectionPermission.view})
      ..confirm(alice, bob);

    final (container, controller, state) = await unlocked();
    final card = PaymentCard(id: 'c1', name: 'Shared', spaceId: space, addedAt: 0);
    await controller.addCard(card);
    container.read(hiddenPasswordsProvider.notifier).report(space, bob.id, chain.state, collections: {'c1': everyone});

    expect(await controller.updateCard(state().cards.single.copyWith(name: 'Changed')), isFalse);
    await controller.deleteCard(state().cards.single);

    expect(state().cards.single.name, 'Shared');
    expect(state().cards.single.isTrashed, isFalse);
    expect(container.read(toastsProvider)?.message, catalog.of(AppLocale.en).t('space.item.readOnly'));
  });

  test('keeps a code and a recovery list of a view-only space, and still lets them be used', () async {
    final space = uuid(0x5a);
    final everyone = uuid(0xe0);
    final alice = Person(1);
    final bob = Person(2);
    SpaceState granting(CollectionPermission permission) =>
        (ChainBuilder(space)
              ..create(alice, collection: everyone)
              ..invite(alice, bob, grants: {everyone: permission})
              ..confirm(alice, bob))
            .state;

    final (container, controller, state) = await unlocked();
    final access = container.read(hiddenPasswordsProvider.notifier);
    access.report(space, bob.id, granting(CollectionPermission.edit));
    await controller.addAccount(
      OtpAccount(id: 'a1', issuer: 'Larkspur', label: 'ada', secret: 'JBSWY3DPEHPK3PXP', type: OtpType.hotp, spaceId: space, addedAt: 0),
    );
    await controller.addBackupService('GitHub', const ['one', 'two']);
    await controller.updateBackupService(state().backupServices.single.copyWith(spaceId: space));
    access.report(space, bob.id, granting(CollectionPermission.view));

    final account = state().accounts.single;
    await controller.updateAccount(account.copyWith(pinned: true, issuer: 'Changed'));
    await controller.deleteAccount(account);
    final service = state().backupServices.single;
    await controller.updateBackupService(service.copyWith(serviceName: 'Changed'));
    await controller.updateBackupService(service.copyWith(codes: const []));
    await controller.deleteBackupService(service.id);

    expect(state().accounts.single.issuer, 'Larkspur');
    expect(state().accounts.single.pinned, isNot(isTrue));
    expect(state().accounts.single.isTrashed, isFalse);
    expect(state().backupServices.single.serviceName, 'GitHub');
    expect(state().backupServices.single.codes, hasLength(2));
    expect(container.read(toastsProvider)?.message, catalog.of(AppLocale.en).t('space.item.readOnly'));

    // The next code of a counter and a code crossed off are uses, not changes
    await controller.updateAccount(state().accounts.single.copyWith(counter: 1));
    await controller.setBackupCodeUsed(service.id, 0, true);

    expect(state().accounts.single.counter, 1);
    expect(state().backupServices.single.codes.first.used, isTrue);
  });
}
