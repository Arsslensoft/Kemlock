// An operation that writes several lists counts a change with each write, so a sync that read the lists between two of its
// saves is dropped instead of writing them back over the later one.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/features/duplicates/dedup_tagger.dart';
import 'package:kemlock/features/duplicates/duplicate_merge.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/models/vault_key.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock/vault/vault_providers.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock/vault/vault_store.dart';

import '../fakes/fake_unlock_keys.dart';
import 'fast_kdf.dart';

/// A vault store whose next save of logins or of accounts waits to be let through.
class _GatedStore extends VaultStore {
  _GatedStore(super.store, super.vaults) : super(deriveKey: fastKdf);

  Completer<void>? logins;
  Completer<void>? accounts;

  @override
  Future<void> saveLogins(List<Login> logins, VaultSession session) async {
    final wait = this.logins;
    this.logins = null;
    if (wait != null) await wait.future;
    await super.saveLogins(logins, session);
  }

  @override
  Future<void> saveAccounts(List<OtpAccount> accounts, VaultSession session) async {
    final wait = this.accounts;
    this.accounts = null;
    if (wait != null) await wait.future;
    await super.saveAccounts(accounts, session);
  }
}

void main() {
  late MessageCatalog catalog;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    catalog = await MessageCatalog.load();
  });

  Future<(VaultController, VaultState Function(), _GatedStore)> unlocked() async {
    final store = KeyValueStore.memory();
    final vaults = VaultRegistry(store);
    final vaultStore = _GatedStore(store, vaults);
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
    await controller.open(await vaultStore.setupVault('pw'));
    return (controller, () => container.read(vaultControllerProvider), vaultStore);
  }

  test('a merge is counted again after the save a sync could have read before', () async {
    final (controller, state, store) = await unlocked();
    await controller.addAccount(OtpAccount(id: 'x', issuer: 'AWS root account', label: 'me', secret: 'JBSWY3DPEHPK3PXP', addedAt: 0));
    await controller.addAccount(OtpAccount(id: 'y', issuer: 'Amazon Web Services', label: 'me', secret: 'JBSWY3DPEHPK3PXP', addedAt: 0));
    await controller.addLogin(Login(id: 'l', name: 'AWS', accountId: state().accounts.first.id, addedAt: 0));
    await controller.addLogin(Login(id: 'm', name: 'AWS too', accountId: state().accounts.last.id, addedAt: 0));

    final gate = store.logins = Completer<void>();
    final merging = controller.mergeDuplicates(MergeChoices(dedupItems(accounts: state().accounts)));
    await pumpEventQueue();
    final seen = state().revision;
    gate.complete();

    expect(await merging, isTrue);
    expect(state().revision, greaterThan(seen));
  });

  test('keys an import brings are counted when they are saved', () async {
    final (controller, state, store) = await unlocked();
    final gate = store.accounts = Completer<void>();
    final importing = controller.imported(
      const [],
      const [],
      keys: const [
        VaultKey(
          id: 'k1',
          name: 'Mail',
          kind: KeyKind.pgp,
          algorithm: 'ed25519',
          privateKey: 'priv-1',
          publicKey: 'pub-1',
          origin: KeyOrigin.generated,
          addedAt: 0,
        ),
      ],
    );
    await pumpEventQueue();
    final seen = state().revision;
    gate.complete();
    await importing;

    expect(state().keys, hasLength(1));
    expect(state().revision, greaterThan(seen));
  });
}
