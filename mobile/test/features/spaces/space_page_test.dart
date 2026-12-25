import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:kemlock/features/spaces/accept_space_sheet.dart';
import 'package:kemlock/features/spaces/km_server_spaces.dart';
import 'package:kemlock/features/spaces/server_space_sheet.dart';
import 'package:kemlock/features/spaces/space_overview.dart';
import 'package:kemlock/features/spaces/space_types.dart';
import 'package:kemlock/features/sync/kemlock/km_account.dart';
import 'package:kemlock/features/sync/kemlock/km_api.dart';
import 'package:kemlock/features/sync/kemlock/km_session.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_app.dart';
import 'chain_kit.dart';
import 'fake_space_server.dart';

// The page of a space as the app builds it (`KmServerSpaces.sheetFor`), on the fake server: what the sheet is handed by
// the source. `space_sheet_test.dart` hands the sheet its own callbacks, so it passes with none of them connected.
void main() {
  final space = uuid(0x5a);
  final everyone = uuid(0xe0);
  final alice = Person(1);
  final bob = Person(2);
  final carol = Person(3);

  /// Alice made the space and confirmed Bob, who can edit "Everyone".
  ChainBuilder shared() => ChainBuilder(space)
    ..create(alice, collection: everyone)
    ..invite(alice, bob, grants: {everyone: CollectionPermission.edit})
    ..confirm(alice, bob)
    ..seal(alice, [const KeyRef.space(), KeyRef.collection(everyone)]);

  KmServerSpaces sourceOf(FakeSpaceServer server, {Person? as}) {
    final me = as ?? alice;
    final account = KmAccount(
      accountId: me.id,
      keyVersion: me.keyVersion,
      rootKey: Uint8List(64),
      kx1PrivateKey: Uint8List(64),
      sig1PrivateKey: Uint8List.fromList(List.filled(64, 9)),
      kx1PublicKey: me.bundle.kx1PublicKey,
      sig1PublicKey: me.bundle.sig1PublicKey,
    );
    final connection = KmConnection(
      api: KmApi(MockClient(server.handle)),
      server: FakeSpaceServer.url,
      session: KmSession(
        userId: me.id,
        deviceId: '00000000-0000-4000-8000-0000000000d1',
        tokens: KmTokens(access: me.id, refresh: 'refresh', accessExpiresAt: 1 << 50, refreshExpiresAt: 1 << 50),
      ),
      save: (_) async {},
    );
    final store = <String, Object?>{};
    Map<String, Object?>? anchors;
    return KmServerSpaces(
      accountId: me.id,
      run: <T>(action) => action(connection, account),
      loadValue: (key) async => store[key],
      saveValue: (key, value) async => store[key] = value,
      loadAnchors: () async => anchors,
      saveAnchors: (value) async => anchors = value,
      chainCrypto: const FakeChainCrypto(),
    );
  }

  /// Lets the source's reads of the server play out until [finder] finds something.
  Future<void> until(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// The page of the space on [server], opened by Alice, who has compared its fingerprint.
  Future<void> open(WidgetTester tester, FakeSpaceServer server) async {
    final source = sourceOf(server);
    await tester.runAsync(() async {
      final contact = await source.readContact(space);
      await source.rememberAnchor(space, contact.anchor!);
    });
    await pumpScreen(tester, Scaffold(body: source.sheetFor((id: space, name: 'Example Co', status: 'owner', inviter: null))));
    await until(tester, find.byType(ServerSpaceSheet));
  }

  testWidgets('offers to replace the keys once a member was removed', (tester) async {
    final chain = shared()..remove(alice, bob, replace: [const KeyRef.space(), KeyRef.collection(everyone)]);

    await open(tester, FakeSpaceServer(space, chain));

    expect(find.byKey(const ValueKey('keys-replace')), findsOneWidget);
  });

  testWidgets('reads the members again after a change, so that one just named shows by that name', (tester) async {
    final server = FakeSpaceServer(space, shared());
    await open(tester, server);
    final member = find.byKey(actionKey('member', bob.id));
    await until(tester, member);
    expect(tester.widget<Text>(member).data, bob.id.substring(0, 8));

    // What the server tells of the member by now, as of a person just invited
    server.memberFacts[bob.id] = {'email': 'bob@example.com'};
    tester.widget<ServerSpaceSheet>(find.byType(ServerSpaceSheet)).onChanged!(server.state);
    await until(tester, find.text('bob@example.com'));

    expect(tester.widget<Text>(member).data, 'bob@example.com');
  });

  testWidgets('tells an invitee who invited them, in the list and beside the fingerprint to compare', (tester) async {
    final server = FakeSpaceServer(space, shared()..invite(alice, carol))
      ..memberFacts[alice.id] = {'email': 'alice@example.com'}
      ..memberFacts[bob.id] = {'email': 'bob@example.com'};
    final source = sourceOf(server, as: carol);

    final entry = (await tester.runAsync(source.load))!.single;
    expect(entry.status, 'invited');
    expect(entry.inviter, (account: alice.id, email: 'alice@example.com'));

    await pumpScreen(tester, Scaffold(body: source.sheetFor(entry)));
    await until(tester, find.byType(AcceptSpaceSheet));
    expect(find.textContaining('alice@example.com'), findsOneWidget);
    expect(find.textContaining(alice.id.substring(0, 8)), findsNothing);

    // Answered, she still can't open the space's name: the page goes on naming the person, not the start of an id
    await pumpScreen(
      tester,
      Scaffold(
        key: const ValueKey('answered'),
        body: source.sheetFor((id: entry.id, name: entry.name, status: 'accepted', inviter: entry.inviter)),
      ),
    );
    await until(tester, find.byType(ServerSpaceSheet));
    expect(find.text('Invitation from alice@example.com'), findsOneWidget);
    expect(find.text(entry.name), findsNothing);

    // The chain says Alice invited her: a server that names someone else is not repeated
    server.listExtra = {'invitedBy': bob.id};
    expect((await tester.runAsync(source.load))!.single.inviter, isNull);
  });

  testWidgets('names nobody once the account is confirmed', (tester) async {
    final server = FakeSpaceServer(space, shared())..memberFacts[alice.id] = {'email': 'alice@example.com'};

    expect((await tester.runAsync(sourceOf(server, as: bob).load))!.single.inviter, isNull);
  });
}
