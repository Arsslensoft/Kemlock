// An item that changes owner gets a new id when its own is a UUID: the server holds an id as the owner's that first wrote it,
// after the item is deleted too. Through the vault controller and the scheduler, over a server that keeps owners that way.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/crypto/account/encoding.dart' show Owner;
import 'package:kemlock/features/spaces/hidden_passwords.dart';
import 'package:kemlock/features/spaces/space_bridge.dart' show JoinOffer;
import 'package:kemlock/features/spaces/space_scope.dart' show spaceCollectionsOf, withSpaceCollections;
import 'package:kemlock/features/sync/kemlock/km_backend.dart';
import 'package:kemlock/features/sync/kemlock/km_files.dart' show kmFileKey;
import 'package:kemlock/features/sync/kemlock/km_models.dart';
import 'package:kemlock/features/sync/kemlock/km_move.dart' show kmMovedId;
import 'package:kemlock/features/sync/removal_guard.dart' show RemovalChoice;
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_merge.dart';
import 'package:kemlock/features/sync/sync_scheduler.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/features/sync/webdav.dart';
import 'package:kemlock/features/vault/last_used.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/models/backup_service.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/models/secure_note.dart';
import 'package:kemlock/vault/attachment_store.dart';
import 'package:kemlock/vault/new_ids.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock/vault/vault_providers.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock/vault/vault_store.dart';
import 'package:kemlock_core/models/item_link.dart';

import '../../fakes/fake_attachments.dart';
import '../../fakes/fake_autofill.dart';
import '../../fakes/fake_unlock_keys.dart';
import '../../vault/fast_kdf.dart';
import '../spaces/chain_kit.dart';
import 'fake_webdav.dart';

const _target = KemlockTarget(
  accountId: '00000000-0000-4000-8000-000000000001',
  email: 'me@example.com',
  servers: [KemlockServer(url: 'https://kem.example.com')],
  deviceId: '00000000-0000-4000-8000-0000000000d1',
);

/// The server's rule: an id belongs to the scope that first wrote it, deleted or not, and another scope's write is left out.
class _Server implements KemlockBackend, KemlockSpacesBackend {
  _Server(this.space);

  final String space;
  static const own = 'own';

  final owners = <String, String>{};
  final live = <String, Set<String>>{};

  /// Every id a run had refused.
  final refused = <String>[];

  /// Refuses every id while set, as no honest server would.
  var refuseAll = false;

  /// The collection a space's run records an entry in, and what each run of a space was given.
  final places = <String, String>{};
  final given = <Map<String, Object?>>[];

  KmSyncResult _run(String scope, Lists local, ScopeState state) {
    final ids = local.ids.toList();
    final taken = [
      for (final id in ids)
        if (refuseAll || owners.putIfAbsent(id, () => scope) != scope) id,
    ];
    refused.addAll(taken);
    final held = live.putIfAbsent(scope, () => {});
    held
      ..removeAll([
        for (final id in state.known)
          if (!ids.contains(id)) id,
      ])
      ..addAll([
        for (final id in ids)
          if (!taken.contains(id)) id,
      ]);
    return (
      doc: SyncDoc(accounts: local.accounts, logins: local.logins, cards: local.cards),
      known: [
        for (final id in ids)
          if (!taken.contains(id)) id,
      ],
      state: const <String, Object?>{},
      skipped: 0,
      takenIds: taken,
    );
  }

  @override
  Future<KmSyncResult> sync(KemlockTarget target, Lists local, ScopeState state, {required int now, RemovalChoice? choice}) async =>
      _run(own, local, state);

  @override
  Future<Map<String, String?>> confirmedSpaces(KemlockTarget target) async => {space: null};

  @override
  Future<KmSyncResult> syncSpace(
    KemlockTarget target,
    String space,
    Lists local,
    ScopeState state, {
    required int now,
    RemovalChoice? choice,
    bool joining = false,
    bool bridged = false,
  }) async {
    given.add(state.extra);
    final run = _run(space, local, state);
    return (
      doc: run.doc,
      known: run.known,
      state: withSpaceCollections(state.extra, {...places, ...spaceCollectionsOf(state.extra)}),
      skipped: run.skipped,
      takenIds: run.takenIds,
    );
  }

  @override
  Future<JoinOffer?> joinOffer(KemlockTarget target, String space, {required int now}) async => null;

  @override
  void dispose() {}
}

class _Timer implements Timer {
  @override
  void cancel() {}

  @override
  bool get isActive => false;

  @override
  int get tick => 0;
}

/// A vault whose cards can't be written while [failCards].
class _Store extends VaultStore {
  _Store(super.store, super.vaults) : super(deriveKey: fastKdf);

  bool failCards = false;

  @override
  Future<void> saveCards(List<PaymentCard> cards, VaultSession session) =>
      failCards ? Future.error(Exception('disk full')) : super.saveCards(cards, session);
}

void main() {
  final space = uuid(0x5a);
  final card = uuid(0xc1);
  final code = uuid(0xa1);
  final login = uuid(0x11);
  late MessageCatalog catalog;
  late ProviderContainer container;
  late _Server server;
  late SyncScheduler scheduler;
  late _Store vaultStore;
  late FakeAutofill autofill;
  // The scheduler's timers, for a test to fire, and what each try at new ids answered
  void Function()? settle;
  void Function(Timer)? period;
  final renewals = <bool>[];

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    catalog = await MessageCatalog.load();
  });

  // As `KmHost.copyKey`: its own bytes each time, since they are zeroed once used
  Future<Uint8List?> copyKey() async => Uint8List(32);
  VaultController vault() => container.read(vaultControllerProvider.notifier);
  Lists lists() => container.read(vaultControllerProvider).lists;
  List<PaymentCard> cards() => container.read(vaultControllerProvider).cards;

  setUp(() async {
    final store = KeyValueStore.memory();
    final vaults = VaultRegistry(store);
    vaultStore = _Store(store, vaults);
    autofill = FakeAutofill();
    container = ProviderContainer(
      overrides: [
        keyValueStoreProvider.overrideWithValue(store),
        messageCatalogProvider.overrideWithValue(catalog),
        vaultRegistryProvider.overrideWithValue(vaults),
        vaultStoreProvider.overrideWithValue(vaultStore),
        FakeUnlockKeys(available: false).asOverride,
        attachmentStoreProvider.overrideWithValue(FakeAttachmentStore()),
        autofill.asOverride,
      ],
    );
    final session = await vaultStore.setupVault('pw');
    await vault().open(session);
    await vaultStore.saveEncryptedValue('backmycodes_sync', const SyncSettings(kemlock: _target).toJson(), session);
    final sync = container.read(syncProvider.notifier);
    await sync.load(session);
    // A member who may change what the space holds
    await sync.keepListedSpaces([space], session);
    final alice = Person(1);
    final chain = ChainBuilder(space)..create(alice, collection: uuid(0xe0));
    container.read(hiddenPasswordsProvider.notifier).report(space, alice.id, chain.state);

    server = _Server(space);
    settle = period = null;
    renewals.clear();
    var clock = 10000;
    scheduler = SyncScheduler(
      store: sync,
      webDav: WebDav(FakeWebDav().client),
      session: session,
      getLists: lists,
      applySynced: vault().applySynced,
      kemlock: server,
      serverSpaces: server,
      renewIds: (refused) async {
        final done = await vault().renewRefused(refused, copyKey);
        renewals.add(done);
        // As the sync host does when the revision rises, which a try that fails raises too
        if (!done) scheduler.userChanged();
        return done;
      },
      clock: () => DateTime.fromMillisecondsSinceEpoch(clock += 1000),
      startTimer: (delay, callback) {
        settle = callback;
        return _Timer();
      },
      startPeriodicTimer: (every, callback) {
        period = callback;
        return _Timer();
      },
    );
    addTearDown(() {
      scheduler.dispose();
      container.dispose();
    });
  });

  Future<void> sync() async {
    container.read(syncProvider.notifier).requestSync();
    await scheduler.idle;
  }

  Future<void> start() async {
    await scheduler.start();
    await scheduler.idle;
  }

  test('there and back: a new id each way, and both scopes sync after', () async {
    await vault().addCard(PaymentCard(id: card, name: 'Visa', addedAt: 0));
    await start();
    expect(server.live[_Server.own], {card});

    expect(await vault().updateCard(cards().single.copyWith(spaceId: space)), isTrue);
    final there = cards().single.id;
    expect(there, isNot(card));
    // What was open by the old id finds it
    expect(container.read(newIdsProvider.notifier).current(card), there);
    await sync();
    await sync();
    expect(server.live[_Server.own], isEmpty);
    expect(server.live[space], {there});

    // A save of the copy a sheet took before the move lands on the item as it is now
    expect(await vault().updateCard(PaymentCard(id: card, name: 'Visa', spaceId: null, addedAt: 0)), isTrue);
    final back = cards().single.id;
    expect({card, there}, isNot(contains(back)));
    expect(cards().single.spaceId, isNull);
    await sync();
    await sync();
    expect(server.live[space], isEmpty);
    expect(server.live[_Server.own], {back});
    expect(server.refused, isEmpty);
    expect(container.read(syncProvider).status.values.map((status) => status.problem), everyElement(isNull));
  });

  test('several at once: each gets a new id, and what names them follows', () async {
    await vault().saveEntries([
      OtpAccount(id: code, issuer: 'Shop', label: 'me', secret: 'JBSWY3DPEHPK3PXP', spaceId: space, addedAt: 0),
      Login(id: login, name: 'Shop', accountId: code, spaceId: space, addedAt: 0),
    ]);
    await start();

    expect(await vault().keepAtHome(space, {code, login}), isTrue);
    final account = lists().accounts.single;
    final held = lists().logins.single;
    expect((account.spaceId, held.spaceId), (null, null));
    expect([account.id, held.id], isNot(anyOf(contains(code), contains(login))));
    expect(held.accountId, account.id);
    await sync();
    await sync();
    expect(server.live[_Server.own], {account.id, held.id});
    expect(server.live[space], isEmpty);
    expect(server.refused, isEmpty);
  });

  test('a vault stuck on an id another owner holds gives it a new one after the run, and syncs again', () async {
    // As a version that moved items under their old ids left it
    server.owners[card] = _Server.own;
    await vault().addCard(PaymentCard(id: card, name: 'Visa', spaceId: space, addedAt: 0));
    await start();

    final held = cards().single;
    // The id every device that sees the refusal makes, so two of them don't each make a copy
    expect((held.id, held.spaceId), (kmMovedId(card, Owner.space(space)), space));
    expect(server.refused, [card]);
    expect(server.live[space], {held.id});
  });

  test('a refused id whose new id the space already holds is joined with it, not made twice', () async {
    final there = kmMovedId(card, Owner.space(space));
    await vault().addCard(PaymentCard(id: card, name: 'Visa', spaceId: space, addedAt: 0));
    await vault().addCard(PaymentCard(id: there, name: 'Visa', spaceId: space, addedAt: 0));

    expect(
      await vault().renewRefused({
        Owner.space(space): {card},
      }, copyKey),
      isTrue,
    );

    expect([for (final held in cards()) held.id], [there]);
  });

  test('a change of ids stopped between two lists is finished when the vault next opens', () async {
    await vault().addCard(PaymentCard(id: card, name: 'Visa', addedAt: 0));
    await vault().addLogin(Login(id: login, name: 'Bank', addedAt: 0, links: [ItemLink(card)]));

    // The logins are saved, naming the new id, and the cards are not
    vaultStore.failCards = true;
    expect(await vault().giveNewIds([card]), isFalse);
    vaultStore.failCards = false;
    vault().lock();
    await vault().open(await vaultStore.unlockVault('pw'));

    final renamed = cards().single.id;
    expect(renamed, isNot(card));
    expect(lists().logins.single.links.ids, {renamed});
    final session = container.read(vaultControllerProvider).session!;
    expect(await vaultStore.loadEncryptedValue(keyPendingRenames, session), isNull);
    expect((await vaultStore.loadCards(session)).single.id, renamed);
  });

  test('two entries joined under a new id keep what is kept for the new one', () async {
    final there = kmMovedId(card, Owner.space(space));
    final sync = container.read(syncProvider.notifier);
    final held = container.read(vaultControllerProvider).session!;
    await sync.placeInScope(space, {card: uuid(0xe0), there: uuid(0xe1)}, held);
    await vault().addCard(PaymentCard(id: card, name: 'Visa', spaceId: space, addedAt: 0));
    await vault().addCard(PaymentCard(id: there, name: 'Visa', spaceId: space, addedAt: 0));
    final used = container.read(lastUsedProvider.notifier);
    used.record(there);
    await used.idle;
    final kept = container.read(lastUsedProvider)[there];
    await Future<void>.delayed(const Duration(milliseconds: 20));
    used.record(card);
    await used.idle;

    expect(
      await vault().renewRefused({
        Owner.space(space): {card},
      }, copyKey),
      isTrue,
    );
    await used.follow();

    final states = await sync.loadScopeStates(held);
    expect(spaceCollectionsOf(states[space]!.extra)[there], uuid(0xe1));
    expect(container.read(lastUsedProvider), {there: kept});
  });

  test('a rename the lists can’t take leaves that item, and what is kept by its id', () async {
    final other = uuid(0xc2);
    final fresh = uuid(0xc9);
    final sync = container.read(syncProvider.notifier);
    final session = container.read(vaultControllerProvider).session!;
    await sync.placeInScope(space, {card: uuid(0xe0), other: uuid(0xe1), login: uuid(0xe0)}, session);
    await vault().saveEntries([
      PaymentCard(id: card, name: 'Visa', spaceId: space, addedAt: 0),
      PaymentCard(id: other, name: 'Amex', spaceId: space, addedAt: 0),
      Login(id: login, name: 'Bank', spaceId: space, addedAt: 0),
    ]);
    final used = container.read(lastUsedProvider.notifier);
    used.record(other);
    await used.idle;

    // The second card can't have the id a login holds
    expect(await vault().renameIds({card: fresh, other: login}), isTrue);
    await used.follow();

    expect({for (final held in cards()) held.id}, {fresh, other});
    expect(lists().logins.single.id, login);
    final ids = container.read(newIdsProvider.notifier);
    expect((ids.current(card), ids.current(other)), (fresh, other));
    final collections = spaceCollectionsOf((await sync.loadScopeStates(session))[space]!.extra);
    expect((collections[fresh], collections[login], collections[other]), (uuid(0xe0), uuid(0xe0), uuid(0xe1)));
    expect(autofill.renamed, {card: fresh});
    expect(container.read(lastUsedProvider).keys, [other]);
    expect(await vaultStore.loadEncryptedValue(keyPendingRenames, session), isNull);
  });

  test('an item given a new id keeps its collection, not the space’s first', () async {
    server.owners[card] = _Server.own;
    server.places[card] = uuid(0xe1);
    await vault().addCard(PaymentCard(id: card, name: 'Visa', spaceId: space, addedAt: 0));
    await start();

    final held = cards().single.id;
    expect(held, isNot(card));
    // The run after the new id was given already knew where it goes
    expect(spaceCollectionsOf(server.given.last)[held], uuid(0xe1));
  });

  test('a note whose files are not on this phone, and can’t be fetched, is not moved', () async {
    final file = NoteAttachment(
      id: 'f1',
      name: 'scan.pdf',
      size: 3,
      type: 'application/pdf',
      key: 'a2V5',
      addedAt: 0,
      extra: {kmFileKey: uuid(0xf1)},
    );
    await vault().saveEntries([
      SecureNote(id: uuid(0xb1), title: 'Papers', attachments: [file], addedAt: 0),
    ]);
    final note = container.read(vaultControllerProvider).notes.single;

    expect(await vault().updateNote(note.copyWith(spaceId: space)), isFalse);
    final held = container.read(vaultControllerProvider).notes.single;
    expect((held.id, held.spaceId), (note.id, null));
  });

  test('a server that refuses every id has them renewed once, not for ever', () async {
    server.refuseAll = true;
    await vault().addCard(PaymentCard(id: card, name: 'Visa', addedAt: 0));
    await start();
    final held = cards().single.id;
    expect(held, isNot(card));
    await sync();
    expect(cards().single.id, held);
  });

  test('without the key for the ids of copies kept apart a refusal is left for later, with nothing changed', () async {
    await vault().addCard(PaymentCard(id: card, name: 'Visa', addedAt: 0));
    final revision = container.read(vaultControllerProvider).revision;

    expect(
      await vault().renewRefused({
        Owner.space(space): {card},
      }, () async => null),
      isFalse,
    );

    expect(cards().single.id, card);
    // Nothing counted as a change, so nothing starts another run
    expect(container.read(vaultControllerProvider).revision, revision);
  });

  test('the key for the ids of copies kept apart is zeroed once they are made', () async {
    await vault().addCard(PaymentCard(id: card, name: 'Visa', addedAt: 0));
    final key = Uint8List(32)..fillRange(0, 32, 7);

    expect(
      await vault().renewRefused({
        Owner.space(space): {card},
      }, () async => key),
      isTrue,
    );

    expect(cards().single.id, isNot(card));
    expect(key, everyElement(0));
  });

  test('new ids that can’t be saved are tried again by the periodic sync, not by each change the try counts', () async {
    server.refuseAll = true;
    await vault().addCard(PaymentCard(id: card, name: 'Visa', addedAt: 0));
    vaultStore.failCards = true;
    await start();
    for (var i = 0; i < 3; i++) {
      settle!();
      await scheduler.idle;
    }
    expect(renewals, [false]);

    period!(_Timer());
    await scheduler.idle;
    expect(renewals, [false, false]);

    scheduler.setVisible(true);
    await scheduler.idle;
    expect(renewals, [false, false, false]);
  });

  test('an old id that is an item again is not followed, and a copy taken before the rename still finds its own', () async {
    await vault().addCard(PaymentCard(id: card, name: 'Mine', addedAt: 0));
    await vault().addLogin(Login(id: login, name: 'Mine', addedAt: 0));
    final mine = cards().single;
    expect(await vault().giveNewIds([card, login]), isTrue);
    final renamed = cards().single.id;
    final renamedLogin = lists().logins.single.id;
    // The space that holds the old id brings its own copy in beside the renamed one
    final theirs = PaymentCard(id: card, name: 'Theirs', spaceId: space, addedAt: 0);
    final theirLogin = Login(id: login, name: 'Theirs', spaceId: space, addedAt: 0);
    expect(await vault().applySynced(Lists(cards: [...cards(), theirs], logins: [...lists().logins, theirLogin])), isTrue);

    final ids = container.read(newIdsProvider.notifier);
    expect(ids.current(card), card);
    expect(ids.currentOf(mine), renamed);
    expect(ids.currentOf(theirs), card);

    // A form opened before the rename saves into its own item
    expect(await vault().updateCard(mine.copyWith(name: 'Mine, edited'), from: mine), isTrue);
    expect({for (final held in cards()) held.id: held.name}, {renamed: 'Mine, edited', card: 'Theirs'});
    // And the space's item, asked for by its id, is the one changed and deleted
    expect(await vault().updateCard(theirs.copyWith(name: 'Theirs, edited'), from: theirs), isTrue);
    await vault().deleteCard(cards().firstWhere((held) => held.id == card));
    expect({for (final held in cards()) held.id: held.name}, {renamed: 'Mine, edited'});
    // Taken home by its own form, the space's login does not go over the person's, which the old id led to
    expect(
      await vault().updateLogin(
        Login(id: login, name: 'Theirs, home', addedAt: 0),
        from: theirLogin,
      ),
      isTrue,
    );
    expect(lists().logins.firstWhere((held) => held.id == renamedLogin).name, 'Mine');
    expect([for (final held in lists().logins) held.name], unorderedEquals(['Mine', 'Theirs, home']));
  });

  for (final home in [true, false]) {
    final way = home ? "a space's item is taken home" : 'the person\'s own goes into the space';
    test('where $way, a login, a code and backup codes change the item their form opened on', () async {
      final backup = uuid(0xb2);
      await vault().saveEntries([
        Login(id: login, name: 'Mine', addedAt: 0),
        OtpAccount(id: code, issuer: 'Mine', label: 'me', secret: 'JBSWY3DPEHPK3PXP', addedAt: 0),
        BackupService(
          id: backup,
          serviceName: 'Mine',
          codes: const [BackupCode(code: 'aaaa')],
          addedAt: 0,
        ),
      ]);
      final myLogin = lists().logins.single;
      final myCode = lists().accounts.single;
      final myBackup = lists().backupServices.single;
      expect(await vault().giveNewIds([login, code, backup]), isTrue);
      final renamed = [lists().logins.single.id, lists().accounts.single.id, lists().backupServices.single.id];

      final theirLogin = Login(id: login, name: 'Theirs', spaceId: space, addedAt: 0);
      final theirCode = OtpAccount(id: code, issuer: 'Theirs', label: 'them', secret: 'KRSXG5CTMVRXEZLU', spaceId: space, addedAt: 0);
      final theirBackup = BackupService(
        id: backup,
        serviceName: 'Theirs',
        codes: const [BackupCode(code: 'bbbb')],
        spaceId: space,
        addedAt: 0,
      );
      expect(
        await vault().applySynced(
          Lists(
            logins: [...lists().logins, theirLogin],
            accounts: [...lists().accounts, theirCode],
            backupServices: [...lists().backupServices, theirBackup],
          ),
        ),
        isTrue,
      );

      // The form opened on the space's items takes them home; the one opened on the person's own, before the rename, shares it
      final name = home ? 'Theirs, home' : 'Mine, shared';
      final to = home ? null : space;
      expect(
        await vault().updateLogin(
          Login(id: login, name: name, spaceId: to, addedAt: 0),
          from: home ? theirLogin : myLogin,
        ),
        isTrue,
      );
      await vault().updateAccount(
        OtpAccount(id: code, issuer: name, label: 'me', secret: 'JBSWY3DPEHPK3PXP', spaceId: to, addedAt: 0),
        from: home ? theirCode : myCode,
      );
      await vault().updateBackupService(
        BackupService(
          id: backup,
          serviceName: name,
          codes: const [BackupCode(code: 'aaaa')],
          spaceId: to,
          addedAt: 0,
        ),
        from: home ? theirBackup : myBackup,
      );

      final names = {
        for (final held in lists().logins) held.id: held.name,
        for (final held in lists().accounts) held.id: held.issuer,
        for (final held in lists().backupServices) held.id: held.serviceName,
      };
      final other = home ? 'Mine' : 'Theirs';
      expect(names.values, unorderedEquals([name, name, name, other, other, other]));
      // The one the form was not opened on is where it was, as it was
      for (final id in home ? renamed : [login, code, backup]) {
        expect(names[id], other);
      }
    });
  }

  test('an id that is not a UUID stays: its item id is made for each owner', () async {
    await vault().addCard(const PaymentCard(id: 'c1', name: 'Visa', addedAt: 0));
    expect(await vault().updateCard(cards().single.copyWith(spaceId: space)), isTrue);
    expect(cards().single.id, 'c1');
  });
}
