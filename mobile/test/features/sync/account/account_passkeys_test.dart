// Account passkeys: listed with their last use, renamed and removed; a new one is not made here, and the sheet says so.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/crypto/account/encoding.dart';
import 'package:kemlock/features/sync/account/account_passkeys.dart';
import 'package:kemlock/ui/ui.dart' show AppAlert;
import 'package:material_ui/material_ui.dart' show ValueKey;

import '../../../helpers/test_app.dart';
import '../sync_screen_kit.dart';
import 'account_kit.dart';

AccountRoutes _routes(List<Map<String, Object?>> passkeys) => AccountRoutes()..on('GET /account/passkeys', (_) => {'passkeys': passkeys});

// The sheet scrolls: the add form's button can be below the fold of the test window, where a tap would miss it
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
    expect(find.byKey(const ValueKey('passkey-add')), findsOneWidget);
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
      ..on(
        'GET /account/passkeys',
        (_) => {
          'passkeys': [
            if (!removed) {'id': 'pk-1', 'name': 'Pixel', 'prf': false},
          ],
        },
      )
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

  group('adding a passkey on the server\'s page', () {
    AccountRoutes addRoutes({bool twoStep = false}) => _routes([])
      ..on('GET /account/two-step', {
        'methods': [
          {'method': 'totp', 'enabled': twoStep},
        ],
        'recoveryCodes': false,
      })
      ..on('GET /account/two-step/setup', {'emailOffered': true})
      ..on('POST /account/passkeys/options', {
        'options': {
          'challenge': 'Y2g',
          'rp': {'name': 'Kemlock'},
          'user': {'id': 'dQ', 'name': 'me'},
        },
      })
      ..on('POST /account/passkeys', {'id': 'pk-9', 'name': 'Work phone', 'prf': true});

    testWidgets('opens the page for the credential, stores it with its name and the PRF wrap, and says so', (tester) async {
      final routes = addRoutes();
      final browser = FakeConnectorBrowser((page) => {'credential': newCredentialJson(), 'prf': b64urlEncode(List.filled(32, 3))});
      await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet(), overrides: [browser.asOverride]);

      await tester.tap(find.byKey(const ValueKey('passkey-add')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('passkey-new-name')), 'Work phone');
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('passkey-make')));
      await tester.tap(find.byKey(const ValueKey('passkey-make')));
      await tester.pumpAndSettle();

      final page = browser.opened.single;
      expect(page.scheme, 'https');
      expect(page.path, '/kem/v1/webauthn');
      final params = Uri.splitQueryString(page.fragment);
      expect(params['mode'], 'create');
      expect(params['redirect'], 'kemlock://sso');
      expect(params.containsKey('prf'), isFalse, reason: 'a passkey may open the vault');
      final body = routes.bodies['POST /account/passkeys']! as Map<String, Object?>;
      expect(body['name'], 'Work phone');
      expect((body['credential']! as Map<String, Object?>)['id'], 'cred-1');
      expect((body['prf']! as Map<String, Object?>)['wrappedKey'], isA<String>());
      expect(body.containsKey('proof'), isFalse);
      expect(find.text(t('kemlock.acct.passkeys.added', {'name': 'Work phone'})), findsOneWidget);
    });

    testWidgets('closing the sheet without an answer stores nothing', (tester) async {
      final routes = addRoutes();
      final browser = FakeConnectorBrowser((page) => null);
      await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet(), overrides: [browser.asOverride]);

      await tester.tap(find.byKey(const ValueKey('passkey-add')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('passkey-make')));
      await tester.tap(find.byKey(const ValueKey('passkey-make')));
      await tester.pumpAndSettle();

      expect(routes.count('POST /account/passkeys'), 0);
      expect(find.byType(AppAlert), findsNothing);
    });

    testWidgets('a page that cannot make credentials yet says to update the server', (tester) async {
      final routes = addRoutes();
      final browser = FakeConnectorBrowser(
        (page) => {
          'credential': {
            'id': 'x',
            'rawId': 'AAAA',
            'response': {'authenticatorData': 'AA', 'clientDataJSON': 'AA', 'signature': 'AA'},
          },
        },
      );
      await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet(), overrides: [browser.asOverride]);

      await tester.tap(find.byKey(const ValueKey('passkey-add')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('passkey-make')));
      await tester.tap(find.byKey(const ValueKey('passkey-make')));
      await tester.pumpAndSettle();

      expect(find.text(t('kemlock.acct.webauthn.problem.connectorOld')), findsOneWidget);
      expect(routes.count('POST /account/passkeys'), 0);
    });

    testWidgets('beside a second step that is on, a fresh code is asked first and sent with the credential', (tester) async {
      final routes = addRoutes(twoStep: true);
      final browser = FakeConnectorBrowser((page) => {'credential': newCredentialJson()});
      await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet(), overrides: [browser.asOverride]);

      await tester.tap(find.byKey(const ValueKey('passkey-add')));
      await tester.pumpAndSettle();
      expect(button(tester, t('kemlock.acct.passkeys.make')).onPressed, isNull);

      await tester.enterText(find.byKey(const ValueKey('account-proof')), '123456');
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('passkey-make')));
      await tester.tap(find.byKey(const ValueKey('passkey-make')));
      await tester.pumpAndSettle();

      expect((routes.bodies['POST /account/passkeys']! as Map<String, Object?>)['proof'], '123456');
    });
  });
}
