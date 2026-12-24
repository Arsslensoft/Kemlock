// An item moved to the Trash (by another device) while the person had it open comes back with what they save, and they
// are told: saved inside the Trash, the change would be seen by nobody and purged with the item.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/core/toasts.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/models/secure_note.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock/vault/vault_providers.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock/vault/vault_store.dart';
import 'package:kemlock_core/models/trash.dart';

import '../fakes/fake_unlock_keys.dart';
import 'fast_kdf.dart';

void main() {
  late MessageCatalog catalog;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    catalog = await MessageCatalog.load();
  });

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
    await controller.open(await vaultStore.setupVault('pw'));
    return (container, controller, () => container.read(vaultControllerProvider));
  }

  String broughtBack(String name) => catalog.of(AppLocale.en).t('vault.snack.editedFromTrash', {'name': name});

  test('a login edited while it was deleted elsewhere comes back with the edit', () async {
    final (container, controller, state) = await unlocked();
    await controller.addLogin(const Login(id: 'l', name: 'Mail', password: 'old', addedAt: 0));
    final opened = state().logins.single;
    await controller.deleteLogin(opened);

    expect(await controller.updateLogin(opened.copyWith(password: 'new'), from: opened), isTrue);

    expect(state().logins.single.password, 'new');
    expect(state().logins.single.isTrashed, isFalse);
    expect(container.read(toastsProvider)?.message, broughtBack('Mail'));
  });

  test('a note and a code do too', () async {
    final (container, controller, state) = await unlocked();
    await controller.addNote(const SecureNote(id: 'n', title: 'Wifi', text: 'old', addedAt: 0));
    final note = state().notes.single;
    await controller.deleteNote(note);

    expect(await controller.updateNote(note.copyWith(text: 'new'), from: note), isTrue);

    expect(state().notes.single.text, 'new');
    expect(container.read(toastsProvider)?.message, broughtBack('Wifi'));

    await controller.addAccount(OtpAccount(id: 'a', issuer: 'Larkspur', label: 'ada', secret: 'JBSWY3DPEHPK3PXP', addedAt: 0));
    await controller.deleteAccount(state().accounts.single);
    // The account sheet saves the edit over the vault's copy, which is in the Trash by now
    await controller.updateAccount(state().allAccounts.single.copyWith(label: 'grace'));

    expect(state().accounts.single.label, 'grace');
  });
}
