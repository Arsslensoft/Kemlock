// A space whose server was restored from an older backup: what the person reads before accepting the shorter chain, and
// the comparison that is asked again afterwards.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/spaces/restored_space_view.dart';
import 'package:kemlock/features/spaces/space_contact.dart';
import 'package:kemlock/features/spaces/space_restore.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_app.dart';
import 'chain_kit.dart';

final _space = uuid(0x5a);
final _everyone = uuid(0xe0);
final _alice = Person(1);
final _bob = Person(2);

ChainBuilder _chain() => ChainBuilder(_space)
  ..create(_alice, collection: _everyone)
  ..invite(_alice, _bob)
  ..confirm(_alice, _bob);

void main() {
  test('after a restore a comparison is asked even of the space’s maker', () {
    final chain = _chain();

    final contact = restoredContact(const FirstContact(kind: ContactKind.creator), chain.state, chain.entries, _alice.id);

    expect(contact.kind, ContactKind.pickOwner);
    expect(contact.candidates, [_bob.id], reason: 'with no other Owner, another confirmed member');
  });

  test('a comparison first contact asks for anyway is left as it is', () {
    const first = FirstContact(kind: ContactKind.compare, person: 'someone');
    final chain = _chain();

    expect(restoredContact(first, chain.state, chain.entries, _bob.id), same(first));
  });

  test('a member alone in the space compares their own fingerprint', () {
    final chain = ChainBuilder(_space)..create(_alice, collection: _everyone);

    final contact = restoredContact(const FirstContact(kind: ContactKind.creator), chain.state, chain.entries, _alice.id);

    expect(contact.kind, ContactKind.compare);
    expect(contact.person, _alice.id);
    expect(contact.canCompare, isTrue);
  });

  Future<void> show(WidgetTester tester, Person account, {required Future<void> Function() onAccept, bool complete = false}) => pumpScreen(
    tester,
    Scaffold(
      body: RestoredSpaceView(
        preview: SpaceRestorePreview(state: _chain().state, acceptedSeq: 5, complete: complete, returning: {_bob.id}),
        account: account.id,
        names: {_bob.id: 'Bob'},
        onAccept: onAccept,
      ),
    ),
  );

  testWidgets('who would be back is named before the shorter chain is accepted', (tester) async {
    var accepted = 0;
    await show(tester, _alice, onAccept: () async => accepted++);

    expect(find.text(t('space.restored.returning', {'names': 'Bob'})), findsOneWidget);
    expect(find.text(t('space.restored.incomplete')), findsOneWidget);
    expect(accepted, 0);
    await tester.ensureVisible(find.byKey(restoredMembersKey));
    await tester.tap(find.byKey(restoredMembersKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(acceptRestoredKey));
    await tester.pumpAndSettle();

    expect(accepted, 1);
  });

  testWidgets('a review that can’t name every change accepts nothing until the whole member list was confirmed', (tester) async {
    var accepted = 0;
    await show(tester, _alice, onAccept: () async => accepted++);

    expect(find.textContaining('Bob · '), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(acceptRestoredKey)).onPressed, isNull);
  });

  testWidgets('a complete review asks for no confirmation of the list', (tester) async {
    await show(tester, _alice, onAccept: () async {}, complete: true);

    expect(find.byKey(restoredMembersKey), findsNothing);
    expect(tester.widget<FilledButton>(find.byKey(acceptRestoredKey)).onPressed, isNotNull);
  });

  testWidgets('a copy that doesn’t show the person as a member is not offered', (tester) async {
    await show(tester, Person(9), onAccept: () async {});

    expect(find.text(t('space.restored.notMember')), findsOneWidget);
    expect(find.byKey(acceptRestoredKey), findsNothing);
  });
}
