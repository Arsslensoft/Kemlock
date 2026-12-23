// Putting an item in a server space: the collections offered, and the one picked recorded for the item.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/cards/card_sheet.dart';
import 'package:kemlock/features/spaces/hidden_passwords.dart';
import 'package:kemlock/features/spaces/space_choices.dart';
import 'package:kemlock/features/spaces/space_types.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:material_ui/material_ui.dart';

import '../../flows/flow_kit.dart';
import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import 'chain_kit.dart';

void main() {
  final space = uuid(0x5a);
  final everyone = uuid(0xe0);
  final finance = uuid(0xe1);
  final alice = Person(1);
  final bob = Person(2);

  /// Bob may view "Everyone", the space's first collection, and edit the other.
  SpaceHold hold() {
    final chain = ChainBuilder(space)
      ..create(alice, collection: everyone)
      ..invite(alice, bob, grants: {everyone: CollectionPermission.view})
      ..collection(alice, finance, grants: {bob.id: CollectionPermission.edit});
    return SpaceHold(chain: chain.state, account: bob.id);
  }

  test('only the collections the account may edit are offered', () {
    final writable = writableCollections(HiddenPasswords({space: hold()}));

    expect(writable, [(space: space, collection: finance, alone: false)]);
  });

  testWidgets('a card is put in the collection picked for it, not the space’s first', (tester) async {
    final app = await startApp(tester, TestApp());
    await createVault(tester);
    final vault = app.container.read(vaultControllerProvider.notifier);
    await vault.addCard(PaymentCard(id: 'c1', name: 'Own Visa', addedAt: 0));
    await tester.pump(const Duration(seconds: 10));
    app.container.read(hiddenPasswordsProvider.notifier).remember(space, hold());

    unawaited(showCardSheet(tester.element(find.byType(Scaffold).first), app.state.cards.single));
    await tester.pumpAndSettle();
    await tapOn(tester, find.text(t('cards.edit')));
    await tapOn(tester, find.text(t('spaces.picker.mine')));
    final label = '${space.substring(0, 8)} · ${finance.substring(0, 8)}';
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
    await tapOn(tester, find.text(t('cards.save')));

    // The sheet says which space it is in
    final name = space.substring(0, 8);
    expect(find.text(t('space.item.in', {'name': name})), findsOneWidget);
    final saved = app.state.cards.single;
    expect(saved.spaceId, space);
    expect(app.container.read(syncProvider.notifier).placedIds[space], {saved.id: finance});
    // An id given anew keeps the collection
    final next = uuid(0xc9);
    await app.container.read(syncProvider.notifier).renameInScopes({saved.id: next}, app.state.session!);
    expect(app.container.read(syncProvider.notifier).placedIds[space]?[next], finance);
  });
}
