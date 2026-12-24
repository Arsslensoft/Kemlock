// A member who may only view a shared space: a change to one of its items would stay on their phone, so it isn't made.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/core/toasts.dart';
import 'package:kemlock/features/logins/login_inbox.dart';
import 'package:kemlock/features/spaces/hidden_passwords.dart';
import 'package:kemlock/features/spaces/space_state.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/models/login.dart';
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

  /// An unlocked vault, with its sync settings read unless [settings] is false.
  Future<(ProviderContainer, VaultController, VaultState Function())> unlocked({bool settings = true}) async {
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
    if (settings) await container.read(syncProvider.notifier).load(session);
    return (container, controller, state);
  }

  /// The chain of the space [space] as Bob, who was granted [permission] on the space's one collection, sees it.
  (SpaceState, String) granted(String space, CollectionPermission permission) {
    final everyone = uuid(0xe0);
    final alice = Person(1);
    final bob = Person(2);
    final chain = ChainBuilder(space)
      ..create(alice, collection: everyone)
      ..invite(alice, bob, grants: {everyone: permission})
      ..confirm(alice, bob);
    return (chain.state, bob.id);
  }

  test('refuses a change to an item of a space while the sync settings are not read', () async {
    final (_, controller, state) = await unlocked(settings: false);
    await controller.addCard(PaymentCard(id: 'c1', name: 'Shared', spaceId: uuid(0x5a), addedAt: 0));
    await controller.addCard(const PaymentCard(id: 'c2', name: 'Mine', addedAt: 0));

    expect(await controller.updateCard(state().cards.first.copyWith(name: 'Changed')), isFalse);
    expect(await controller.updateCard(state().cards.last.copyWith(name: 'Changed too')), isTrue);
    expect(state().cards.map((card) => card.name), ['Shared', 'Changed too']);
  });

  test('keeps what AutoFill saved over a view-only login as a login of the person\'s own', () async {
    final space = uuid(0x5a);
    final (container, controller, state) = await unlocked();
    await controller.addLogin(
      Login(
        id: 'l1',
        name: 'Shared',
        username: 'ada',
        password: 'theirs',
        websites: const ['larkspur.example'],
        spaceId: space,
        addedAt: 0,
      ),
    );
    final (chain, bob) = granted(space, CollectionPermission.view);
    container.read(hiddenPasswordsProvider.notifier).report(space, bob, chain);
    LoginInboxRecord saved(String password) =>
        LoginInboxRecord.login(id: 'l1', name: 'Larkspur', username: 'ada', password: password, site: 'larkspur.example', at: 5);

    // The same password changes nothing
    expect(await controller.takeLoginRecords([saved('theirs')]), (added: 0, updated: 0));
    expect(await controller.takeLoginRecords([saved('mine')]), (added: 1, updated: 0));
    expect(await controller.takeLoginRecords([saved('mine')]), (added: 0, updated: 0));

    final shared = state().logins.firstWhere((login) => login.id == 'l1');
    final own = state().logins.firstWhere((login) => login.id != 'l1');
    expect(shared.password, 'theirs');
    expect((own.password, own.spaceId), ('mine', null));
    expect(state().logins, hasLength(2));
  });

  test('adds nothing new to a space that lets the account write nowhere', () async {
    final space = uuid(0x5a);
    final (container, controller, state) = await unlocked();
    final (chain, bob) = granted(space, CollectionPermission.view);
    container.read(hiddenPasswordsProvider.notifier).report(space, bob, chain);

    expect(await controller.addCard(PaymentCard(id: 'c1', name: 'New', spaceId: space, addedAt: 0)), isFalse);

    expect(state().cards, isEmpty);
    expect(container.read(toastsProvider)?.message, catalog.of(AppLocale.en).t('space.item.readOnly'));
  });

  test('marks no breach, moves no code and switches no login of a view-only space', () async {
    final space = uuid(0x5a);
    final (container, controller, state) = await unlocked();
    await controller.addAccount(
      OtpAccount(id: 'a1', issuer: 'Shared', label: 'ada', secret: 'JBSWY3DPEHPK3PXP', spaceId: space, addedAt: 0),
    );
    await controller.addAccount(OtpAccount(id: 'a2', issuer: 'Mine', label: 'ada', secret: 'KRSXG5CTMVRXEZLU', addedAt: 0));
    await controller.addLogin(Login(id: 'l1', name: 'Shared', spaceId: space, addedAt: 0));
    final (chain, bob) = granted(space, CollectionPermission.view);
    container.read(hiddenPasswordsProvider.notifier).report(space, bob, chain);
    final shared = state().accounts.firstWhere((account) => account.issuer == 'Shared');
    final own = state().accounts.firstWhere((account) => account.issuer == 'Mine');

    await controller.reorderAccounts([shared.id, own.id]);
    await controller.dismissBreach('Larkspur', accountIds: [shared.id]);
    expect(container.read(toastsProvider)?.message, catalog.of(AppLocale.en).t('space.item.readOnly'));
    await controller.deleteAccount(shared, forever: true);
    expect(await controller.replaceLogins([state().logins.single.copyWith(name: 'Changed')]), isFalse);

    final kept = state().accounts.firstWhere((account) => account.id == shared.id);
    expect((kept.order, kept.breachesDismissed), (null, null));
    expect(state().accounts.firstWhere((account) => account.id == own.id).order, 1);
    expect(state().logins.single.name, 'Shared');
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
