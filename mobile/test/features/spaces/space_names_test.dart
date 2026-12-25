// The names of the server spaces and their collections: the last ones read are kept sealed in the vault and show while the
// server can't be asked, and a read that failed is made again while a screen shows them.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/features/cards/card_sheet.dart';
import 'package:kemlock/features/spaces/hidden_passwords.dart';
import 'package:kemlock/features/spaces/kept_space_names.dart';
import 'package:kemlock/features/spaces/km_server_spaces.dart' show KmServerSpaces;
import 'package:kemlock/features/spaces/server_spaces_list.dart';
import 'package:kemlock/features/spaces/space_choices.dart';
import 'package:kemlock/features/spaces/space_policies_provider.dart';
import 'package:kemlock/features/spaces/space_state.dart';
import 'package:kemlock/features/sync/kemlock/km_api.dart';
import 'package:kemlock/features/sync/kemlock/km_models.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock/vault/vault_providers.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock/vault/vault_store.dart';
import 'package:kemlock_core/features/spaces/space_names.dart' show SpaceNames;
import 'package:material_ui/material_ui.dart';

import '../../fakes/fake_unlock_keys.dart';
import '../../flows/flow_kit.dart';
import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import '../../vault/fast_kdf.dart';
import 'chain_kit.dart';

/// The server as the names are read from it, answering as the test says.
class _Server extends KmServerSpaces {
  _Server()
    : super(
        accountId: uuid(2),
        run: <T>(action) => Future<T>.error(StateError('only the names are asked for')),
        loadValue: (key) async => null,
        saveValue: (key, value) async {},
      );

  /// Thrown by the listing, or by the read of the collections' names, while set.
  KmError? failure;
  KmError? collectionFailure;

  /// The space's name, or null for one that didn't open, which the listing gives as the start of its id.
  String? spaceName = 'Harbour team';
  String status = 'member';
  var loads = 0;

  @override
  Future<List<ServerSpaceEntry>> load() async {
    loads++;
    if (failure case final failure?) throw failure;
    return [(id: uuid(0x5a), name: spaceName ?? uuid(0x5a).substring(0, 8), status: status, inviter: null)];
  }

  @override
  Future<SpaceNames> openNames(String space, SpaceState chain) async {
    if (collectionFailure case final failure?) throw failure;
    return (space: spaceName, collections: {uuid(0xe1): 'Finance'}, groups: const <String, String>{});
  }
}

void main() {
  final space = uuid(0x5a);
  final other = uuid(0x5b);
  final everyone = uuid(0xe0);
  final finance = uuid(0xe1);
  final alice = Person(1);
  final bob = Person(2);
  const refused = KmError(KmProblem.rateLimited, status: 429);
  late MessageCatalog catalog;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    catalog = await MessageCatalog.load();
  });

  ChainBuilder chain() => ChainBuilder(space)
    ..create(alice, collection: everyone)
    ..invite(alice, bob, grants: {everyone: CollectionPermission.view})
    ..confirm(alice, bob)
    ..collection(alice, finance, grants: {'user:${bob.id}': CollectionPermission.edit});

  /// An unlocked vault of Bob's, who may edit "Finance" in the space, whose names [server] answers.
  Future<TestApp> startWith(WidgetTester tester, _Server server) async {
    final app = await startApp(tester, TestApp(), overrides: [serverSpacesSourceProvider.overrideWithValue(server)]);
    await createVault(tester);
    app.container.read(hiddenPasswordsProvider.notifier).remember(space, SpaceHold(chain: chain().state, account: bob.id));
    return app;
  }

  /// The names as a screen that shows them reads them, until it is closed.
  Future<ProviderSubscription<SpaceNamesRead>> show(WidgetTester tester, TestApp app) async {
    final shown = app.container.listen(serverSpaceNamesProvider, (_, _) {});
    await tester.pumpAndSettle();
    return shown;
  }

  Future<void> close(WidgetTester tester, ProviderSubscription<SpaceNamesRead> shown) async {
    shown.close();
    await tester.pumpAndSettle();
  }

  KeptSpaceNames keptBy(TestApp app) => app.container.read(syncProvider).spaceNames;

  testWidgets('a read that fails shows the names read before, and one that goes through later replaces them', (tester) async {
    final server = _Server();
    final app = await startWith(tester, server);
    var shown = await show(tester, app);
    expect(shown.read().spaces[space], 'Harbour team');
    expect(shown.read().collections[finance], 'Finance');
    await close(tester, shown);

    server.failure = refused;
    shown = await show(tester, app);
    expect(shown.read().spaces[space], 'Harbour team');
    expect(shown.read().collections[finance], 'Finance');

    server
      ..failure = null
      ..spaceName = 'Harbour crew';
    final asked = server.loads;
    await tester.pump(spaceNamesRetry);
    await tester.pumpAndSettle();
    expect(server.loads, asked + 1);
    expect(shown.read().spaces[space], 'Harbour crew');
    expect(keptBy(app).spaces[space], 'Harbour crew');

    // Once it went through there is nothing to ask again
    await tester.pump(spaceNamesRetry * 3);
    expect(server.loads, asked + 1);
    await close(tester, shown);
  });

  testWidgets('a failed read is made again after a pause, and no longer once nothing shows the names', (tester) async {
    final server = _Server()..failure = refused;
    final app = await startWith(tester, server);
    final shown = await show(tester, app);
    expect(server.loads, 1);
    expect(shown.read().spaces, isEmpty, reason: 'never read: the screens show the id');

    await tester.pump(spaceNamesRetry - const Duration(seconds: 1));
    expect(server.loads, 1);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(server.loads, 2);

    await close(tester, shown);
    await tester.pump(spaceNamesRetry * 3);
    expect(server.loads, 2);
  });

  testWidgets('collections refused after the spaces were listed keep the space’s name and are asked again', (tester) async {
    final server = _Server()..collectionFailure = refused;
    final app = await startWith(tester, server);
    final shown = await show(tester, app);
    expect(shown.read().spaces[space], 'Harbour team');
    expect(shown.read().collections, isEmpty);

    server.collectionFailure = null;
    await tester.pump(spaceNamesRetry);
    await tester.pumpAndSettle();
    expect(shown.read().collections[finance], 'Finance');
    await close(tester, shown);
  });

  testWidgets('a name that didn’t open replaces none, and one never read is asked for again', (tester) async {
    final server = _Server()..spaceName = null;
    final app = await startWith(tester, server);
    var shown = await show(tester, app);
    expect(shown.read().spaces[space], space.substring(0, 8));
    expect(keptBy(app).spaces, isEmpty);

    server.spaceName = 'Harbour team';
    await tester.pump(spaceNamesRetry);
    await tester.pumpAndSettle();
    expect(shown.read().spaces[space], 'Harbour team');
    await close(tester, shown);

    server.spaceName = null;
    shown = await show(tester, app);
    expect(shown.read().spaces[space], 'Harbour team');
    expect(keptBy(app).spaces[space], 'Harbour team');
    final asked = server.loads;
    await tester.pump(spaceNamesRetry * 3);
    expect(server.loads, asked, reason: 'there is a name to show');
    await close(tester, shown);
  });

  testWidgets('a space that waits for its comparison is not asked for again and again', (tester) async {
    final server = _Server()
      ..spaceName = null
      ..status = 'compare';
    final app = await startWith(tester, server);
    final shown = await show(tester, app);
    final asked = server.loads;
    await tester.pump(spaceNamesRetry * 10);
    await tester.pumpAndSettle();
    expect(server.loads, asked);
    await close(tester, shown);
  });

  testWidgets('reads that go on failing are made less and less often', (tester) async {
    final server = _Server()..failure = refused;
    final app = await startWith(tester, server);
    final shown = await show(tester, app);
    for (final times in [1, 2, 4]) {
      final asked = server.loads;
      await tester.pump(spaceNamesRetry * times - const Duration(seconds: 1));
      expect(server.loads, asked, reason: 'not before ${spaceNamesRetry * times}');
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(server.loads, asked + 1);
    }
    await close(tester, shown);
  });

  testWidgets('a sync that goes through ends the wait after failed reads', (tester) async {
    final server = _Server()..failure = refused;
    final app = await startWith(tester, server);
    final shown = await show(tester, app);
    await tester.pump(spaceNamesRetry);
    await tester.pump(spaceNamesRetry * 2);
    final asked = server.loads;
    server.failure = null;
    final sync = app.container.read(syncProvider.notifier);
    sync.setScopeStatus('kemlock', ScopeStatus(lastSyncAt: DateTime.now().millisecondsSinceEpoch + 1));
    await tester.pumpAndSettle();
    expect(server.loads, asked + 1);
    expect(shown.read().spaces[space], 'Harbour team');
    await close(tester, shown);
  });

  testWidgets('the picker shows the names read before while the server refuses, and the new ones once it answers', (tester) async {
    final server = _Server()..failure = refused;
    final app = await startWith(tester, server);
    await app.container
        .read(vaultControllerProvider.notifier)
        .addCard(PaymentCard(id: 'c1', name: 'Own Visa', cardholder: 'Bob', addedAt: 0));
    await app.container
        .read(syncProvider.notifier)
        .keepSpaceNames(
          app.state.session!,
          account: null,
          spaces: {space: 'Harbour team'},
          collections: {
            space: {finance: 'Finance'},
          },
        );
    await tester.pump(const Duration(seconds: 10));

    unawaited(showCardSheet(tester.element(find.byType(Scaffold).first), app.state.cards.single));
    await tester.pumpAndSettle();
    await tapOn(tester, find.text(t('cards.edit')));
    await tapOn(tester, find.text(t('spaces.picker.mine')));
    await tester.tap(find.text('Harbour team · Finance').last);
    await tester.pumpAndSettle();
    expect(find.text('Harbour team · Finance'), findsOneWidget);

    server
      ..failure = null
      ..spaceName = 'Harbour crew';
    await tester.pump(spaceNamesRetry);
    await tester.pumpAndSettle();
    expect(find.text('Harbour crew · Finance'), findsOneWidget);
  });

  testWidgets('the names of a space the account is no longer in don’t stay behind', (tester) async {
    final server = _Server();
    final app = await startWith(tester, server);
    final sync = app.container.read(syncProvider.notifier);
    await sync.keepSpaceNames(
      app.state.session!,
      account: null,
      spaces: {other: 'Old team'},
      collections: {
        other: {uuid(0xe2): 'Old files'},
      },
    );

    final shown = await show(tester, app);

    expect(keptBy(app).spaces, {space: 'Harbour team'});
    expect(keptBy(app).collections.keys, [space]);
    expect(shown.read().spaces.containsKey(other), isFalse);
    await close(tester, shown);

    // A run's listing does the same, with no picker open
    await sync.keepListedSpaces(const [], app.state.session!);
    expect(keptBy(app), const KeptSpaceNames());
  });

  test('keeps the names sealed for one vault, which no other vault reads and which go with it', () async {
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
    final sync = container.read(syncProvider.notifier);
    final session = await vaultStore.setupVault('pw');
    await container.read(vaultControllerProvider.notifier).open(session);
    await sync.load(session);

    await sync.keepSpaceNames(session, account: null, spaces: {space: 'Harbour team'});

    final sealed = store.getItem(keySpaceNames)!;
    expect(sealed, isNot(contains('Harbour')));
    expect(vaultStore.sealedValueKeys(mainVault), contains(keySpaceNames), reason: 'sealed again when the key pair is replaced');
    // Read back after the next unlock, before anything is asked of the server
    sync.unload();
    expect(container.read(syncProvider).spaceNames, const KeptSpaceNames());
    await sync.load(session);
    expect(container.read(syncProvider).spaceNames.spaces, {space: 'Harbour team'});
    // And it names the space in the messages of its policies
    container.read(spacePoliciesProvider.notifier).report(space, bob.id, chain().state);
    expect(container.read(spacePoliciesProvider).nameOf(space), 'Harbour team');

    sync.unload();
    vaults.active = 'second';
    final second = await vaultStore.setupVault('pw2', id: 'second');
    await sync.load(second);
    expect(container.read(syncProvider).spaceNames, const KeptSpaceNames());

    // A read that ends after its vault locked writes nothing, here or there
    session.wipe();
    await sync.keepSpaceNames(session, account: null, spaces: {space: 'Late'});
    expect(store.getItem(keySpaceNames), sealed);
    expect(vaultStore.sealedValueKeys('second'), isNot(contains(vaults.vaultKey(keySpaceNames, 'second'))));
    expect(container.read(syncProvider).spaceNames, const KeptSpaceNames());

    vaults.removeVaultData(mainVault);
    expect(store.getItem(keySpaceNames), isNull);
  });

  test('forgets the names when the account signs out, and takes none read by another account', () async {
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
    final sync = container.read(syncProvider.notifier);
    final session = await vaultStore.setupVault('pw');
    await sync.load(session);
    final target = KemlockTarget(accountId: bob.id, email: 'bob@example.com', servers: const [], deviceId: uuid(0xd1));
    await sync.saveSettings(noSync.copyWith(kemlock: target), session);

    await sync.keepSpaceNames(session, account: alice.id, spaces: {space: 'Theirs'});
    expect(store.getItem(keySpaceNames), isNull);
    await sync.keepSpaceNames(session, account: bob.id, spaces: {space: 'Harbour team'});
    expect(store.getItem(keySpaceNames), isNotNull);

    await sync.saveSettings(noSync, session);

    expect(store.getItem(keySpaceNames), isNull);
    expect(container.read(syncProvider).spaceNames, const KeptSpaceNames());
  });

  test('a row of the list shows the name read before where the listing couldn’t open one', () {
    final entries = [
      (id: space, name: space.substring(0, 8), status: 'member', inviter: null),
      (id: other, name: 'Family', status: 'owner', inviter: null),
    ];

    expect(openedNames(entries), {other: 'Family'});
    expect(withKeptNames(entries, KeptSpaceNames(spaces: {space: 'Harbour team', other: 'Old name'})), [
      (id: space, name: 'Harbour team', status: 'member', inviter: null),
      (id: other, name: 'Family', status: 'owner', inviter: null),
    ]);
    expect(KeptSpaceNames.fromJson(KeptSpaceNames(spaces: {space: 'Harbour team'}).toJson()).spaces, {space: 'Harbour team'});
  });
}
