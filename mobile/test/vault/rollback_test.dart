// A save that fails takes back only what it changed, in the lists as they are then: what a sync brought in while it ran stays,
// or the next run would read it as deleted here.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/features/sync/sync_merge.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/vault/edit_rebase.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock/vault/vault_providers.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock/vault/vault_store.dart';
import 'package:kemlock_core/models/item_history.dart';

import '../fakes/fake_unlock_keys.dart';
import 'fast_kdf.dart';

/// A vault store whose next save of logins or of accounts waits to be let through, and then fails.
class _FailingStore extends VaultStore {
  _FailingStore(super.store, super.vaults) : super(deriveKey: fastKdf);

  Completer<void>? logins;
  Completer<void>? accounts;

  @override
  Future<void> saveLogins(List<Login> logins, VaultSession session) async {
    final wait = this.logins;
    this.logins = null;
    if (wait != null) {
      await wait.future;
      throw StateError('disk full');
    }
    await super.saveLogins(logins, session);
  }

  @override
  Future<void> saveAccounts(List<OtpAccount> accounts, VaultSession session) async {
    final wait = this.accounts;
    this.accounts = null;
    if (wait != null) {
      await wait.future;
      throw StateError('disk full');
    }
    await super.saveAccounts(accounts, session);
  }
}

void main() {
  late MessageCatalog catalog;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    catalog = await MessageCatalog.load();
  });

  Future<(VaultController, VaultState Function(), _FailingStore)> unlocked({DateTime Function()? clock}) async {
    final store = KeyValueStore.memory();
    final vaults = VaultRegistry(store);
    final vaultStore = _FailingStore(store, vaults);
    final container = ProviderContainer(
      overrides: [
        keyValueStoreProvider.overrideWithValue(store),
        messageCatalogProvider.overrideWithValue(catalog),
        vaultRegistryProvider.overrideWithValue(vaults),
        vaultStoreProvider.overrideWithValue(vaultStore),
        if (clock != null) clockProvider.overrideWithValue(clock),
        FakeUnlockKeys(available: false).asOverride,
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(vaultControllerProvider.notifier);
    await controller.open(await vaultStore.setupVault('pw'));
    return (controller, () => container.read(vaultControllerProvider), vaultStore);
  }

  const remote = Login(id: 'r', name: 'Remote', addedAt: 0);

  test('a failed edit takes back its own change, not what a sync brought meanwhile', () async {
    final (controller, state, store) = await unlocked();
    await controller.addLogin(const Login(id: 'l', name: 'Bank', addedAt: 0));
    final mine = state().logins.single;

    final gate = store.logins = Completer<void>();
    final saving = controller.updateLogin(mine.copyWith(name: 'Bank, edited'), from: mine);
    await pumpEventQueue();
    // Another device's note on the item being saved, and an item of its own
    expect(
      await controller.applySynced(
        Lists(
          logins: [
            state().logins.single.copyWith(note: 'from the other phone'),
            remote,
          ],
        ),
      ),
      isTrue,
    );
    gate.complete();

    expect(await saving, isFalse);
    expect(
      {for (final held in state().logins) held.id: (held.name, held.note)},
      {'l': ('Bank', 'from the other phone'), 'r': ('Remote', null)},
    );
  });

  test('a failed move to the Trash leaves what a sync brought meanwhile', () async {
    final (controller, state, store) = await unlocked();
    await controller.addLogin(const Login(id: 'l', name: 'Bank', addedAt: 0));

    final gate = store.logins = Completer<void>();
    final deleting = controller.deleteLogin(state().logins.single);
    await pumpEventQueue();
    expect(await controller.applySynced(Lists(logins: [...state().allLogins, remote])), isTrue);
    gate.complete();
    await deleting;

    expect([for (final held in state().logins) held.id], ['l', 'r']);
  });

  test('a failed add takes out the new item alone', () async {
    final (controller, state, store) = await unlocked();
    const theirs = OtpAccount(id: 'r', issuer: 'Remote', label: 'me', secret: 'JBSWY3DPEHPK3PXP', addedAt: 0);

    final gate = store.accounts = Completer<void>();
    final adding = controller.addAccount(const OtpAccount(id: '', issuer: 'New', label: 'me', secret: 'KRSXG5CTMVRXEZLU', addedAt: 0));
    await pumpEventQueue();
    expect(await controller.applySynced(Lists(accounts: [...state().allAccounts, theirs])), isTrue);
    gate.complete();
    await adding;

    expect([for (final held in state().accounts) held.issuer], ['Remote']);
  });

  test('a failed add is a change too, so a sync writing meanwhile writes again', () async {
    final (controller, state, store) = await unlocked();

    final gate = store.logins = Completer<void>();
    final adding = controller.addLogin(const Login(id: 'l', name: 'Bank', addedAt: 0));
    await pumpEventQueue();
    final counted = state().revision;
    gate.complete();
    await adding;

    expect(state().logins, isEmpty);
    expect(state().revision, counted + 1);
  });

  test('a change a sync stored before its save failed is taken out of storage too', () async {
    final (controller, state, store) = await unlocked();
    await controller.addLogin(const Login(id: 'l', name: 'Bank', addedAt: 0));
    final mine = state().logins.single;

    final gate = store.logins = Completer<void>();
    final saving = controller.updateLogin(mine.copyWith(name: 'Bank, edited'), from: mine);
    await pumpEventQueue();
    expect(await controller.applySynced(Lists(logins: [...state().allLogins, remote])), isTrue);
    gate.complete();
    expect(await saving, isFalse);
    await pumpEventQueue();

    final stored = await store.loadLogins(state().session!);
    expect({for (final held in stored) held.id: held.name}, {'l': 'Bank', 'r': 'Remote'});
  });

  test('a purge that cannot be saved waits for the next unlock, so it starts no round of syncs', () async {
    var days = 0;
    final (controller, state, store) = await unlocked(clock: () => DateTime.utc(2026).add(Duration(days: days)));
    await controller.addLogin(const Login(id: 'l', name: 'Bank', addedAt: 0));
    await controller.deleteLogin(state().logins.single);
    days = 31;

    final gate = store.logins = Completer<void>();
    final purging = controller.purgeTrash();
    await pumpEventQueue();
    gate.complete();
    await purging;
    await pumpEventQueue();
    final counted = state().revision;

    await controller.purgeTrash();

    expect(state().revision, counted);
    expect([for (final held in state().allLogins) held.id], ['l']);
  });

  test('what a failed change added to the versions and old passwords goes, and what sync added stays', () {
    const old = Login(id: 'l', name: 'Bank', password: 'p0', addedAt: 0);
    final written = old.withPassword('p1', 2000);
    ItemVersion version(int at, String name) => ItemVersion(at: at, data: {'name': name});
    final synced = withVersions(
      written.copyWith(
        note: 'theirs',
        previousPasswords: [
          ...written.previousPasswords!,
          const PreviousPassword(password: 'x', until: 1),
        ],
      ),
      [version(1000, 'Older bank')],
    );

    final back = takenBack<Login>([old], [written], [synced]).single;

    expect((back.password, back.note), ('p0', 'theirs'));
    expect([for (final held in back.previousPasswords!) held.password], ['x']);
    expect([for (final held in versionsOf(back)) held.data['name']], ['Older bank']);

    // A password another device set since is its own to keep
    final changed = synced.copyWith(password: 'p2');
    expect(takenBack<Login>([old], [written], [changed]).single.password, 'p2');
  });

  test('a password set again while its save failed keeps the one before in the old passwords and the versions', () {
    const first = Login(id: 'l', name: 'Bank', password: 'p0', addedAt: 0);
    // Each save records the content it replaces
    Login changed(Login from, String password, int at) =>
        withVersions(from.withPassword(password, at), [ItemVersion(at: at, data: contentOf(from.toJson())), ...versionsOf(from)]);
    final second = changed(first, 'p1', 1000);
    final third = changed(second, 'p2', 2000);

    final back = takenBack<Login>([first], [second], [third]).single;

    expect(back.password, 'p2');
    expect([for (final held in back.previousPasswords!) held.password], ['p1', 'p0']);
    expect([for (final held in versionsOf(back)) held.data['password']], ['p1', 'p0']);
  });

  test('what a failed change took out goes back in its place, and what changed since stays', () {
    const a = Login(id: 'a', name: 'A', addedAt: 0);
    const b = Login(id: 'b', name: 'B', addedAt: 0);
    const c = Login(id: 'c', name: 'C', addedAt: 0);
    const d = Login(id: 'd', name: 'D', addedAt: 0);
    final renamedA = a.copyWith(name: 'A2');
    final renamedC = c.copyWith(name: 'C2');

    // The change renamed a and c, took b out and added d. Meanwhile c was deleted elsewhere and e came in
    const e = Login(id: 'e', name: 'E', addedAt: 0);
    final back = takenBack<Login>([a, b, c], [renamedA, renamedC, d], [renamedA, d, e]);

    expect([for (final held in back) held.name], ['A', 'B', 'E']);
  });
}
