// Account passkeys: listed with their last use, renamed and removed; a new one is not made here, and the sheet says so.
import 'package:flutter/material.dart' show ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/account/account_passkeys.dart';

import '../../../helpers/test_app.dart';
import 'account_kit.dart';

AccountRoutes _routes(List<Map<String, Object?>> passkeys) => AccountRoutes()..on('GET /account/passkeys', (_) => {'passkeys': passkeys});

void main() {
  setUpAll(makeAccountOwner);

  testWidgets('lists the passkeys, marks the one that opens the vault, and says where to add one', (tester) async {
    final routes = _routes([
      {'id': 'pk-1', 'name': 'Pixel', 'prf': true, 'createdAt': '2026-11-01T08:00:00Z', 'lastUsedAt': '2026-11-20T08:00:00Z'},
      {'id': 'pk-2', 'name': 'Laptop', 'prf': false, 'createdAt': '2026-11-02T08:00:00Z'},
    ]);
    await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet());

    expect(find.text('Pixel'), findsOneWidget);
    expect(find.text('Laptop'), findsOneWidget);
    expect(find.text(t('kemlock.acct.passkeys.prf')), findsOneWidget);
    expect(find.text(t('kemlock.acct.passkeys.used', {'when': t('kemlock.devices.never')})), findsOneWidget);
    expect(find.text(t('kemlock.acct.passkeys.addElsewhere')), findsOneWidget);
  });

  testWidgets('renaming sends the new name', (tester) async {
    final routes = _routes([
      {'id': 'pk-1', 'name': 'Pixel', 'prf': false},
    ])..on('PATCH /account/passkeys/pk-1', <String, Object?>{});
    await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet());

    await tester.tap(find.byKey(const ValueKey('passkey-rename-pk-1')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('passkey-name')), '  Work phone ');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('passkey-rename-save')));
    await tester.pumpAndSettle();

    expect(routes.bodies['PATCH /account/passkeys/pk-1'], {'name': 'Work phone'});
  });

  testWidgets('removing a passkey deletes it by its id and reads the list again', (tester) async {
    var removed = false;
    final routes = AccountRoutes()
      ..on('GET /account/passkeys', (_) => {
        'passkeys': [
          if (!removed) {'id': 'pk-1', 'name': 'Pixel', 'prf': false},
        ],
      })
      ..on('DELETE /account/passkeys/pk-1', (_) {
        removed = true;
        return <String, Object?>{};
      });
    await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet());

    await tester.tap(find.byKey(const ValueKey('passkey-remove-pk-1')));
    await tester.pumpAndSettle();

    expect(routes.count('DELETE /account/passkeys/pk-1'), 1);
    expect(find.text('Pixel'), findsNothing);
    expect(find.text(t('kemlock.acct.passkeys.none')), findsOneWidget);
  });
}
