import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/core/toasts.dart';
import 'package:kemlock/features/logins/login_inbox.dart';
import 'package:kemlock/features/sync/sync_merge.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/models/backup_service.dart';
import 'package:kemlock/models/identity.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/models/passkey.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/models/secure_note.dart';
import 'package:kemlock/models/vault_file.dart';
import 'package:kemlock/models/vault_key.dart';
import 'package:kemlock/vault/biometrics.dart';
import 'package:kemlock/vault/pending_deletions.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock/vault/vault_providers.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock/vault/vault_store.dart';
import 'package:kemlock_core/models/trash.dart';
import 'package:kemlock_core/vault/trash.dart';

import '../fakes/fake_unlock_keys.dart';
import 'fast_kdf.dart';

class _NoBiometrics implements Biometrics {
  @override
  Future<bool> isAvailable() async => false;

  @override
  Future<bool> authenticate(String reason) async => false;
}

/// A vault store whose saves of logins fail on demand, as a full disk would.
class _FlakyStore extends VaultStore {
  _FlakyStore(super.store, super.vaults) : super(deriveKey: fastKdf);

  bool failSaves = false;

  @override
  Future<void> saveLogins(List<Login> logins, VaultSession session) =>
      failSaves ? Future.error(Exception('disk full')) : super.saveLogins(logins, session);
}

const _day = 24 * 60 * 60 * 1000;

const _mail = Login(id: 'l1', name: 'Larkspur Mail', username: 'ada@example.org', password: 'pw-1', addedAt: 1);
const _site = Login(
  id: 'l1',
  name: 'Larkspur Mail',
  username: 'ada@example.org',
  password: 'pw-1',
  websites: ['larkspur.example'],
  addedAt: 1,
);
const _bank = Login(id: 'l2', name: 'Bank', username: 'ada', password: 'pw-2', addedAt: 1);
const _visa = PaymentCard(id: 'c1', name: 'Everyday Visa', number: '4111111111111111', addedAt: 1);
const _me = Identity(id: 'i1', name: 'Ada', addedAt: 1);
const _note = SecureNote(id: 'n1', title: 'Wi-Fi', addedAt: 1);
const _key = VaultKey(
  id: 'k1',
  name: 'Deploy',
  kind: KeyKind.ssh,
  algorithm: 'ed25519',
  privateKey: 'AA==',
  origin: KeyOrigin.generated,
  addedAt: 1,
);
const _passkey = Passkey(id: 'p1', credentialId: 'AQ', rpId: 'example.com', userHandle: 'dQ', userName: 'ada', privateKey: 'k', addedAt: 1);
const _file = VaultFile(
  id: 'f1',
  name: 'Lease.pdf',
  file: NoteAttachment(id: 'att-1', name: 'Lease.pdf', size: 10, key: 'AAAA', addedAt: 1),
  addedAt: 1,
);
const _code = OtpAccount(id: 'o1', issuer: 'GitHub', label: 'ada', secret: 'JBSWY3DPEHPK3PXP', addedAt: 1);

void main() {
  late MessageCatalog catalog;
  late KeyValueStore store;
  late VaultRegistry vaults;
  late _FlakyStore vaultStore;
  late ProviderContainer container;
  var now = DateTime.utc(2026, 12, 7, 12);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    catalog = await MessageCatalog.load();
  });

  setUp(() {
    store = KeyValueStore.memory();
    vaults = VaultRegistry(store);
    vaultStore = _FlakyStore(store, vaults);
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
  ToastMessage? toast() => container.read(toastsProvider);
  String t(String id, [Map<String, Object?> args = const {}]) => catalog.of(AppLocale.en).t(id, args);
  int ms() => now.millisecondsSinceEpoch;

  /// A vault holding one item of every kind, open.
  Future<VaultSession> openFull({List<Login> logins = const [_mail, _bank]}) async {
    final session = await vaultStore.setupVault('pw');
    await vaultStore.saveLogins(logins, session);
    await vaultStore.saveCards([_visa], session);
    await vaultStore.saveIdentities([_me], session);
    await vaultStore.saveNotes([_note], session);
    await vaultStore.saveKeys([_key], session);
    await vaultStore.savePasskeys([_passkey], session);
    await vaultStore.saveFiles([_file], session);
    await vaultStore.saveAccounts([_code], session);
    await controller().open(session);
    await pumpEventQueue();
    return session;
  }

  group('delete moves an item to the Trash', () {
    test('a login stays in the vault, saved with its trashedAt, and leaves every list the screens read', () async {
      final session = await openFull();

      await controller().deleteLogin(state().logins.first);

      expect(state().logins.map((login) => login.id), ['l2']);
      expect(state().allLogins.map((login) => login.id), ['l1', 'l2']);
      expect(state().allLogins.first.trashedAt, ms());
      expect(state().allLogins.first.updatedAt, ms());
      expect(state().trashCount, 1);
      expect(toast()?.message, t('vault.snack.loginRemoved', {'name': 'Larkspur Mail'}));
      expect(toast()?.actionLabel, t('app.undo'));
      // Saved, so sync carries it, and it is what the next opening reads
      expect((await vaultStore.loadLogins(session)).first.trashedAt, ms());
      expect(state().lists.logins, hasLength(2));
      expect(state().liveLists.logins, hasLength(1));
    });

    test('every kind goes to the Trash', () async {
      await openFull();

      await controller().deleteLogin(state().logins.first);
      await controller().deleteCard(state().cards.single);
      await controller().deleteIdentity(state().identities.single);
      await controller().deleteNote(state().notes.single);
      await controller().deleteKey(state().keys.single);
      await controller().deletePasskey(state().passkeys.single);
      await controller().deleteFile(state().files.single);
      await controller().deleteAccount(state().accounts.single);

      expect(state().trashCount, 8);
      expect(
        [
          state().logins,
          state().cards,
          state().identities,
          state().notes,
          state().keys,
          state().passkeys,
          state().files,
          state().accounts,
        ].map((list) => list.length),
        [1, 0, 0, 0, 0, 0, 0, 0],
      );
      expect(state().trash.entries.map((entry) => entry.kind).toSet(), TrashKind.values.toSet());
    });

    test('Undo takes it back out, as just changed, in its place', () async {
      await openFull();
      await controller().deleteLogin(state().logins.first);
      now = now.add(const Duration(seconds: 3));

      toast()!.onAction!();
      await pumpEventQueue();

      expect(state().logins.map((login) => login.id), ['l1', 'l2']);
      expect(state().logins.first.isTrashed, isFalse);
      expect(state().logins.first.updatedAt, ms());
      expect(state().trashCount, 0);
    });

    test('a failed save puts the list back as it was, and says so', () async {
      await openFull();
      final before = state().allLogins;

      vaultStore.failSaves = true;
      await controller().deleteLogin(state().logins.first);

      expect(state().allLogins, before);
      expect(state().trashCount, 0);
      expect(toast()?.message, t('vault.snack.loginRemoveFailed'));
    });

    test('a code moved to a security key is deleted for good', () async {
      await openFull();

      await controller().deleteAccount(state().accounts.single, forever: true);

      expect(state().allAccounts, isEmpty);
      expect(state().trashCount, 0);
    });

    test('an item the web vault trashed is in the Trash when the vault opens, and not in the lists', () async {
      final session = await vaultStore.setupVault('pw');
      await vaultStore.saveLogins([
        Login.fromJson({'id': 'w1', 'name': 'From the web', 'addedAt': 1, 'trashedAt': DateTime.utc(2026, 12, 1).toIso8601String()}),
        _bank,
      ], session);
      await controller().open(session);

      expect(state().logins.map((login) => login.id), ['l2']);
      expect(state().trash.entries.single.id, 'w1');
    });

    test('the lists the screens read are the same object while nothing is in the Trash', () async {
      await openFull();

      expect(identical(state().logins, state().allLogins), isTrue);

      await controller().deleteLogin(state().logins.first);

      expect(identical(state().logins, state().logins), isTrue);
      expect(identical(state().cards, state().allCards), isTrue);
    });
  });

  group('restoring', () {
    test('takes items out of the Trash and says so', () async {
      await openFull();
      await controller().deleteLogin(state().logins.first);
      await controller().deleteNote(state().notes.single);
      now = now.add(const Duration(minutes: 1));

      expect(await controller().restoreFromTrash(['l1', 'n1']), isTrue);

      expect(state().trashCount, 0);
      expect(state().logins.map((login) => login.id), ['l1', 'l2']);
      expect(state().notes.single.updatedAt, ms());
      expect(toast()?.message, t('trash.snack.restored'));
    });

    test('an item restored after a sync brought its trash is the later copy, so sync keeps it', () async {
      await openFull();
      await controller().deleteLogin(state().logins.first);
      final trashed = state().allLogins.first;
      now = now.add(const Duration(minutes: 1));
      await controller().restoreFromTrash(['l1']);

      final merged = mergeScope(
        Lists(logins: [state().allLogins.first]),
        const [],
        SyncDoc(logins: [trashed]),
        now: ms(),
      ).doc.logins;

      expect(merged.firstWhere((login) => login.id == 'l1').isTrashed, isFalse);
    });

    test('Undo of a vault that was locked since does nothing', () async {
      final session = await openFull();
      await controller().deleteLogin(state().logins.first);
      final undo = toast()!.onAction!;
      controller().lock();
      await controller().open(await vaultStore.unlockVault('pw'));
      await pumpEventQueue();
      expect(identical(state().session, session), isFalse);

      undo();
      await pumpEventQueue();

      expect(state().trashCount, 1);
    });
  });

  group('deleting for good', () {
    test('removes only items that are in the Trash, with a toast', () async {
      final session = await openFull();
      await controller().deleteLogin(state().logins.first);

      expect(await controller().deleteForever(['l1', 'l2']), isTrue);

      expect(state().allLogins.map((login) => login.id), ['l2']);
      expect((await vaultStore.loadLogins(session)).map((login) => login.id), ['l2']);
      expect(toast()?.message, t('trash.snack.deleted'));
    });

    test('empties the Trash and nothing else', () async {
      final session = await openFull();
      await controller().deleteLogin(state().logins.first);
      await controller().deleteCard(state().cards.single);
      await controller().deleteAccount(state().accounts.single);

      expect(await controller().emptyTrash(), isTrue);

      expect(state().trashCount, 0);
      expect(state().allCards, isEmpty);
      expect(state().allAccounts, isEmpty);
      expect(state().allLogins.map((login) => login.id), ['l2']);
      expect(await vaultStore.loadCards(session), isEmpty);
      expect(state().notes, hasLength(1));
      expect(toast()?.message, t('trash.snack.emptied'));
    });

    test('is one more change for sync: the revision moves on', () async {
      await openFull();
      await controller().deleteLogin(state().logins.first);
      final before = state().revision;

      await controller().deleteForever(['l1']);

      expect(state().revision, greaterThan(before));
    });
  });

  group('the purge', () {
    test('does not run as the vault opens: a vault that syncs purges after its first sync (TH-C1)', () async {
      final session = await vaultStore.setupVault('pw');
      await vaultStore.saveLogins([_mail.movedToTrash(ms() - 31 * _day)], session);

      await controller().open(session);
      await pumpEventQueue();

      expect(state().allLogins.map((login) => login.id), ['l1']);
    });

    test('deletes what was trashed 30 days ago, not what is newer, and notes each deletion\'s trash time for the sync', () async {
      final session = await vaultStore.setupVault('pw');
      await vaultStore.saveLogins([_mail.movedToTrash(ms() - 30 * _day), _bank.movedToTrash(ms() - 29 * _day)], session);
      await vaultStore.saveNotes([_note.movedToTrash(ms() - 45 * _day)], session);

      await controller().open(session);
      await controller().purgeTrash();
      await pumpEventQueue();

      final pending = container.read(pendingDeletionsProvider).dates;
      expect(pending['l1'], ms() - 30 * _day);
      expect(pending['n1'], ms() - 45 * _day);

      expect(state().allLogins.map((login) => login.id), ['l2']);
      expect(state().allNotes, isEmpty);
      expect((await vaultStore.loadLogins(session)).map((login) => login.id), ['l2']);
      expect(await vaultStore.loadNotes(session), isEmpty);
    });

    test('runs on what sync brought, when the host calls it after the sync', () async {
      await openFull();
      final lists = state().lists;
      final synced = Lists(
        logins: [lists.logins.first.movedToTrash(ms() - 31 * _day), lists.logins.last],
        cards: lists.cards,
        identities: lists.identities,
        notes: lists.notes,
        keys: lists.keys,
        passkeys: lists.passkeys,
        files: lists.files,
        accounts: lists.accounts,
        backupServices: lists.backupServices,
        keyAccounts: lists.keyAccounts,
        contacts: lists.contacts,
        settings: lists.settings,
      );

      await controller().applySynced(synced);
      await pumpEventQueue();
      expect(state().allLogins, hasLength(2), reason: 'applying what sync merged purges nothing by itself');

      await controller().purgeTrash();

      expect(state().allLogins.map((login) => login.id), ['l2']);
    });

    test('leaves a vault with nothing to purge alone: no change, no revision', () async {
      await openFull();
      final revision = state().revision;

      await controller().purgeTrash();

      expect(state().revision, revision);
    });
  });

  group('the login inbox', () {
    LoginInboxRecord saved(String password, {String id = 'l1', String? site = 'larkspur.example'}) =>
        LoginInboxRecord.login(id: id, name: 'Larkspur Mail', site: site, username: 'ada@example.org', password: password, at: ms());

    test('brings back a login that was deleted since, with the password', () async {
      await openFull();
      await controller().deleteLogin(state().logins.first);

      expect(await controller().takeLoginRecords([saved('again')]), (added: 1, updated: 0));

      expect(state().logins.map((login) => login.id), ['l1', 'l2']);
      expect(state().logins.first.password, 'again');
      expect(state().trashCount, 0);
    });

    test('saves a new login beside a trashed one of the same site and username', () async {
      await openFull(logins: [_site]);
      await controller().deleteLogin(state().logins.single);

      expect(await controller().takeLoginRecords([saved('other', id: 'new-id')]), (added: 1, updated: 0));

      expect(state().logins.single.id, 'new-id');
      expect(state().trashCount, 1);
    });
  });

  group('an import and the Trash (TH-M3)', () {
    test('brings back a login whose id is in the Trash, with the imported content, instead of skipping it', () async {
      await openFull();
      await controller().deleteLogin(state().logins.first);
      expect(state().logins.map((login) => login.id), ['l2']);

      await controller().imported(state().allAccounts, state().allBackupServices, logins: [_mail.copyWith(name: 'Mail from the file')]);

      expect(state().allLogins.map((login) => login.id), ['l1', 'l2'], reason: 'the id is not added twice');
      final back = state().logins.firstWhere((login) => login.id == 'l1');
      expect(back.name, 'Mail from the file');
      expect(back.isTrashed, isFalse);
    });

    test('a service the web vault trashed is out of the lists the screens read, and kept in what is saved (TH-M1)', () async {
      final session = await vaultStore.setupVault('pw');
      final trashed = const BackupService(id: 's1', serviceName: 'Mail', codes: [], addedAt: 1).movedToTrash(5);
      await vaultStore.saveBackupServices([trashed], session);

      await controller().open(session);
      await pumpEventQueue();

      expect(state().backupServices, isEmpty);
      expect(state().allBackupServices.single.id, 's1');
      expect(state().lists.backupServices.single.id, 's1');
      expect(state().liveLists.backupServices, isEmpty);
    });
  });
}
