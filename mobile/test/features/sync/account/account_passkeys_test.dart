// Account passkeys: listed with their last use, renamed and removed; a new one is made on the server's page. Adding and removing
// take a fresh proof: the master password proved again while no second step is on, else a code.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kemlock/crypto/account/encoding.dart';
import 'package:kemlock/features/settings/auto_lock.dart';
import 'package:kemlock/features/sync/account/account_passkeys.dart';
import 'package:kemlock/features/sync/kemlock/km_platform_passkey.dart';
import 'package:kemlock/models/passkey.dart';
import 'package:kemlock/platform/platform_passkeys.dart';
import 'package:kemlock/ui/ui.dart' show AppAlert;
import 'package:material_ui/material_ui.dart' show FilledButton, ValueKey;

import '../../../fakes/fake_security_keys.dart';
import '../../../helpers/test_app.dart';
import '../sync_screen_kit.dart';
import 'account_kit.dart';

AccountRoutes _routes(List<Map<String, Object?>> passkeys) => AccountRoutes()..on('GET /account/passkeys', (_) => {'passkeys': passkeys});

Future<void> _enterPassword(WidgetTester tester, [String password = 'the password']) async {
  final field = find.byKey(const ValueKey('account-proof-password'));
  await tester.ensureVisible(field);
  await tester.enterText(field, password);
  await tester.pump();
}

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

  AccountRoutes removeRoutes({bool twoStep = false}) {
    var removed = false;
    return AccountRoutes()
      ..on(
        'GET /account/passkeys',
        (_) => {
          'passkeys': [
            if (!removed) {'id': 'pk-1', 'name': 'Pixel', 'prf': false},
          ],
        },
      )
      ..on('GET /account/two-step', {
        'methods': [
          {'method': 'totp', 'enabled': twoStep},
        ],
        'recoveryCodes': false,
      })
      ..on('GET /account/two-step/setup', {'emailOffered': true})
      ..on('DELETE /account/passkeys/pk-1', (_) {
        removed = true;
        return <String, Object?>{};
      });
  }

  Future<void> askToRemove(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('passkey-remove-pk-1')));
    await tester.pumpAndSettle();
  }

  testWidgets('removing a passkey asks for the master password first, proves it, deletes by id and reads the list again', (tester) async {
    final routes = removeRoutes();
    final finalization = await answerPasswordProof(routes);
    await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet());

    await askToRemove(tester);
    expect(routes.count('DELETE /account/passkeys/pk-1'), 0, reason: 'the proof comes first');
    final confirm = find.byKey(const ValueKey('passkey-remove-confirm-pk-1'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

    await _enterPassword(tester);
    await tester.ensureVisible(confirm);
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    expect(routes.bodies['DELETE /account/passkeys/pk-1'], {
      'proof': {
        'password': {'loginState': 'LS', 'finalization': finalization},
      },
    });
    expect(find.text('Pixel'), findsNothing);
    expect(find.text(t('kemlock.acct.passkeys.none')), findsOneWidget);
    expect(find.text(t('kemlock.acct.passkeys.removed', {'name': 'Pixel'})), findsOneWidget);
    expect(find.byKey(const ValueKey('account-proof-password')), findsNothing, reason: 'the password is not kept');
  });

  testWidgets('beside a second step that is on, removing asks for a code and never offers the password', (tester) async {
    final routes = removeRoutes(twoStep: true);
    await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet());

    await askToRemove(tester);
    expect(find.byKey(const ValueKey('account-proof-password')), findsNothing);
    expect(find.byKey(const ValueKey('account-proof-use-password')), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('account-proof')), '654321');
    await tester.pump();
    final confirm = find.byKey(const ValueKey('passkey-remove-confirm-pk-1'));
    await tester.ensureVisible(confirm);
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    expect(routes.bodies['DELETE /account/passkeys/pk-1'], {'proof': '654321'});
  });

  testWidgets('a wrong or spent proof is said in plain words, and the passkey stays', (tester) async {
    final routes = removeRoutes(twoStep: true)
      ..on(
        'DELETE /account/passkeys/pk-1',
        http.Response(
          jsonEncode({
            'type': 'urn:kemlock:problem:invalid-request',
            'title': 'invalid',
            'status': 400,
            'detail': 'the code is wrong or has run out: ask for another',
          }),
          400,
          headers: {'content-type': 'application/problem+json'},
        ),
      );
    await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet());

    await askToRemove(tester);
    await tester.enterText(find.byKey(const ValueKey('account-proof')), '000000');
    await tester.pump();
    final confirm = find.byKey(const ValueKey('passkey-remove-confirm-pk-1'));
    await tester.ensureVisible(confirm);
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    expect(find.text(t('kemlock.acct.problem.proofWrong')), findsOneWidget);
    expect(find.text('Pixel'), findsOneWidget);
  });

  testWidgets('a passkey-only account sees proof fields when removing a passkey and sends a passkey proof', (tester) async {
    final routes = removeRoutes()..on('GET /account/profile', profileJson({'hasPassword': false}));
    answerPasskeyProofOptions(routes);
    final passkeys = FakePlatformPasskeys();
    await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet(), passkeys: passkeys);

    await askToRemove(tester);
    expect(find.byKey(const ValueKey('account-proof-password')), findsNothing, reason: 'no password to prove with');
    expect(find.byKey(const ValueKey('account-proof-passkey')), findsOneWidget);
    final confirm = find.byKey(const ValueKey('passkey-remove-confirm-pk-1'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);

    await tester.ensureVisible(confirm);
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    expect(routes.count('POST /account/two-factor/proof/webauthn/options'), 1);
    expect(routes.bodies['DELETE /account/passkeys/pk-1'], {
      'proof': {'webauthn': passkeys.expectedCredential},
    });
    expect(find.text('Pixel'), findsNothing);
    expect(find.text(t('kemlock.acct.passkeys.removed', {'name': 'Pixel'})), findsOneWidget);
  });

  testWidgets('a passkey-only account can switch to a code when removing a passkey, and never sends a blank proof', (tester) async {
    final routes = removeRoutes()
      ..on('GET /account/profile', profileJson({'hasPassword': false}))
      ..on('POST /account/two-factor/proof', <String, Object?>{});
    await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet());

    await askToRemove(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('account-proof-use-code')));
    await tester.tap(find.byKey(const ValueKey('account-proof-use-code')));
    await tester.pumpAndSettle();

    final confirm = find.byKey(const ValueKey('passkey-remove-confirm-pk-1'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull, reason: 'a blank proof is never sent');

    await tester.tap(find.byKey(const ValueKey('account-proof-send')));
    await tester.pumpAndSettle();
    expect(routes.count('POST /account/two-factor/proof'), 1);

    await tester.enterText(find.byKey(const ValueKey('account-proof')), '654321');
    await tester.pump();
    await tester.ensureVisible(confirm);
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    expect(routes.bodies['DELETE /account/passkeys/pk-1'], {'proof': '654321'});
  });

  testWidgets('a passkey-only account on a phone with no passkeys of its own, as on iOS, starts with a code', (tester) async {
    final routes = removeRoutes()..on('GET /account/profile', profileJson({'hasPassword': false}));
    final passkeys = FakePlatformPasskeys(supported: false);
    await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet(), passkeys: passkeys);

    await askToRemove(tester);

    expect(find.byKey(const ValueKey('account-proof')), findsOneWidget);
    expect(find.byKey(const ValueKey('account-proof-send')), findsOneWidget);
    expect(find.byKey(const ValueKey('account-proof-passkey')), findsNothing);
    expect(find.byKey(const ValueKey('account-proof-use-passkey')), findsOneWidget, reason: 'a security key still can');
  });

  testWidgets('dismissing the passkey proof prompt removes nothing and shows no error', (tester) async {
    final routes = removeRoutes()..on('GET /account/profile', profileJson({'hasPassword': false}));
    answerPasskeyProofOptions(routes);
    final passkeys = FakePlatformPasskeys(cancelled: true);
    await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet(), passkeys: passkeys);

    await askToRemove(tester);
    final confirm = find.byKey(const ValueKey('passkey-remove-confirm-pk-1'));
    await tester.ensureVisible(confirm);
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    expect(routes.count('DELETE /account/passkeys/pk-1'), 0);
    expect(find.byType(AppAlert), findsNothing);
    expect(find.text('Pixel'), findsOneWidget);
  });

  testWidgets('auto-lock is held while the phone\'s passkey prompt is up', (tester) async {
    final routes = removeRoutes()..on('GET /account/profile', profileJson({'hasPassword': false}));
    answerPasskeyProofOptions(routes);
    final passkeys = FakePlatformPasskeys();
    final kit = await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet(), passkeys: passkeys);
    final holds = kit.container.read(autoLockHoldsProvider);
    bool? held;
    passkeys.onGet = () => held = holds.isHeld;

    await askToRemove(tester);
    final confirm = find.byKey(const ValueKey('passkey-remove-confirm-pk-1'));
    await tester.ensureVisible(confirm);
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    expect(held, isTrue);
    expect(holds.isHeld, isFalse);
  });

  // The credential provider is not the only holder of the account's passkeys: a hardware key is asked too
  for (final (name, code, named) in [
    ('the provider fails', 'failed', true),
    ('the provider holds none', 'noCredential', true),
    ('the site does not name the app', null, false),
  ]) {
    testWidgets('a passkey proof goes on to the security key when $name', (tester) async {
      final routes = removeRoutes()..on('GET /account/profile', profileJson({'hasPassword': false}));
      answerPasskeyProofOptions(routes);
      if (!named) routes.on('GET /.well-known/assetlinks.json', <Object?>[]);
      final passkeys = FakePlatformPasskeys(error: code == null ? null : KmPlatformPasskeyError(code));
      final kit = await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet(), passkeys: passkeys);
      // An NFC sheet the person closes: enough to see that the key was asked for, and that closing it is a cancel
      kit.phone
        ..phone = FakeSecurityKeys.iphone
        ..cancelNextNfcSheet = true;

      await askToRemove(tester);
      final confirm = find.byKey(const ValueKey('passkey-remove-confirm-pk-1'));
      await tester.ensureVisible(confirm);
      await tester.tap(confirm);
      await tester.pumpAndSettle();

      expect(passkeys.requests, hasLength(named ? 1 : 0));
      expect(kit.phone.calls.where((call) => call.startsWith('beginNfc')), hasLength(1));
      expect(routes.count('DELETE /account/passkeys/pk-1'), 0);
      expect(find.byType(AppAlert), findsNothing);
    });
  }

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

    testWidgets('opens the page for the credential, stores it with its name, the PRF wrap and the password proved after the touch', (
      tester,
    ) async {
      final routes = addRoutes();
      final finalization = await answerPasswordProof(routes);
      final browser = FakeConnectorBrowser((page) => {'credential': newCredentialJson(), 'prf': b64urlEncode(List.filled(32, 3))});
      await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet(), overrides: [browser.asOverride]);

      await tester.tap(find.byKey(const ValueKey('passkey-add')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('passkey-new-name')), 'Work phone');
      await tester.pump();
      expect(button(tester, t('kemlock.acct.passkeys.make')).onPressed, isNull, reason: 'a proof is always asked');
      await _enterPassword(tester);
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
      expect(body['proof'], {
        'password': {'loginState': 'LS', 'finalization': finalization},
      });
      // The login state is made after the authenticator was touched, never before: it is short-lived
      // The password is checked before the credential is made, and proved again, with a new login state, after the touch
      final logins = [
        for (final (i, call) in routes.calls.indexed)
          if (call == 'POST /auth/opaque/start') i,
      ];
      final options = routes.calls.indexOf('POST /account/passkeys/options');
      expect(logins, hasLength(2));
      expect(logins.first, lessThan(options));
      expect(logins.last, greaterThan(options));
      expect(find.byKey(const ValueKey('account-proof-password')), findsNothing, reason: 'the password is not kept');
      expect(find.text(t('kemlock.acct.passkeys.added', {'name': 'Work phone'})), findsOneWidget);
    });

    testWidgets('closing the sheet without an answer stores nothing', (tester) async {
      final routes = addRoutes();
      await answerPasswordProof(routes);
      final browser = FakeConnectorBrowser((page) => null);
      await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet(), overrides: [browser.asOverride]);

      await tester.tap(find.byKey(const ValueKey('passkey-add')));
      await tester.pumpAndSettle();
      await _enterPassword(tester);
      await tester.ensureVisible(find.byKey(const ValueKey('passkey-make')));
      await tester.tap(find.byKey(const ValueKey('passkey-make')));
      await tester.pumpAndSettle();

      expect(routes.count('POST /account/passkeys'), 0);
      expect(
        routes.count('POST /auth/opaque/start'),
        1,
        reason: 'the password was checked first; no proof is made for a prompt that was dismissed',
      );
      expect(find.byType(AppAlert), findsNothing);
    });

    testWidgets('a page that cannot make credentials yet says to update the server', (tester) async {
      final routes = addRoutes();
      await answerPasswordProof(routes);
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
      await _enterPassword(tester);
      await tester.ensureVisible(find.byKey(const ValueKey('passkey-make')));
      await tester.tap(find.byKey(const ValueKey('passkey-make')));
      await tester.pumpAndSettle();

      expect(find.text(t('kemlock.acct.webauthn.problem.connectorOld')), findsOneWidget);
      expect(routes.count('POST /account/passkeys'), 0);
    });

    testWidgets('a passkey the server refuses is said not to be added, and is signalled as unknown', (tester) async {
      final routes = addRoutes(twoStep: true)
        ..on(
          'POST /account/passkeys',
          http.Response(
            jsonEncode({'type': 'urn:kemlock:problem:invalid-request', 'title': 'invalid', 'status': 400}),
            400,
            headers: {'content-type': 'application/problem+json'},
          ),
        );
      final browser = FakeConnectorBrowser((page) => {'credential': newCredentialJson()});
      final signalled = <String>[];
      await openAccountWidget(
        tester,
        routes,
        () => const KemlockPasskeysSheet(),
        overrides: [browser.asOverride, passkeySignalProvider.overrideWithValue((rpId, id) async => signalled.add(id))],
      );

      await tester.tap(find.byKey(const ValueKey('passkey-add')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('account-proof')), '123456');
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('passkey-make')));
      await tester.tap(find.byKey(const ValueKey('passkey-make')));
      await tester.pumpAndSettle();

      expect(signalled, [newCredentialJson()['rawId']]);
      expect(
        find.text(t('kemlock.acct.passkeys.notAdded', {'reason': t('kemlock.acct.problem.refused')})),
        findsOneWidget,
      );
    });

    for (final (name, rp, held) in [
      ('one the vault held before the page opened', 'kem.example.com', true),
      ('one of a site that isn\'t the server\'s', 'example.org', false),
    ]) {
      testWidgets('a refusal never takes back $name', (tester) async {
        final routes = addRoutes(twoStep: true)
          ..on('POST /account/passkeys/options', {
            'options': {
              'challenge': 'Y2g',
              'rp': {'id': rp, 'name': 'Kemlock'},
              'user': {'id': 'dQ', 'name': 'me'},
            },
          })
          ..on(
            'POST /account/passkeys',
            http.Response(
              jsonEncode({'type': 'urn:kemlock:problem:invalid-request', 'title': 'invalid', 'status': 400}),
              400,
              headers: {'content-type': 'application/problem+json'},
            ),
          );
        final browser = FakeConnectorBrowser((page) => {'credential': newCredentialJson()});
        final signalled = <String>[];
        final kit = await openAccountWidget(
          tester,
          routes,
          () => const KemlockPasskeysSheet(),
          overrides: [browser.asOverride, passkeySignalProvider.overrideWithValue((rpId, id) async => signalled.add(id))],
          before: (kit) async {
            if (!held) return;
            await kit.vault.addPasskey(
              Passkey(
                id: 'p1',
                credentialId: newCredentialJson()['rawId']! as String,
                rpId: rp,
                userHandle: 'dQ',
                userName: 'me',
                privateKey: 'k',
                addedAt: 1,
              ),
            );
          },
        );

        await tester.tap(find.byKey(const ValueKey('passkey-add')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const ValueKey('account-proof')), '123456');
        await tester.pump();
        await tester.ensureVisible(find.byKey(const ValueKey('passkey-make')));
        await tester.tap(find.byKey(const ValueKey('passkey-make')));
        await tester.pumpAndSettle();

        expect(signalled, isEmpty);
        expect(kit.vaultState.allPasskeys.where((passkey) => passkey.trashedAt != null), isEmpty);
        expect(find.text(t('kemlock.acct.passkeys.notAdded', {'reason': t('kemlock.acct.problem.refused')})), findsOneWidget);
      });
    }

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
      expect(routes.count('POST /auth/opaque/start'), 0, reason: 'the password is never offered beside a step that is on');
    });

    testWidgets('a wrong password is found before the authenticator is asked, so no credential is left on the device', (tester) async {
      final routes = addRoutes();
      await answerPasswordProof(routes);
      final browser = FakeConnectorBrowser((page) => {'credential': newCredentialJson()});
      await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet(), overrides: [browser.asOverride]);

      await tester.tap(find.byKey(const ValueKey('passkey-add')));
      await tester.pumpAndSettle();
      await _enterPassword(tester, 'not the password');
      await tester.ensureVisible(find.byKey(const ValueKey('passkey-make')));
      await tester.tap(find.byKey(const ValueKey('passkey-make')));
      await tester.pumpAndSettle();

      expect(find.text(t('kemlock.acct.problem.wrongPassword')), findsOneWidget);
      expect(routes.count('POST /account/passkeys/options'), 0, reason: 'nothing was started on the server');
      expect(browser.opened, isEmpty, reason: 'the connector page was never opened');
      expect(routes.count('POST /account/passkeys'), 0);
    });

    testWidgets('a passkey-only account adding another passkey sees proof fields and sends a passkey proof', (tester) async {
      final routes = addRoutes()
        ..on('GET /account/passkeys', {
          'passkeys': [
            {'id': 'pk-1', 'name': 'Pixel', 'prf': true},
          ],
        })
        ..on('GET /account/profile', profileJson({'hasPassword': false}));
      answerPasskeyProofOptions(routes);
      final browser = FakeConnectorBrowser((page) => {'credential': newCredentialJson()});
      final passkeys = FakePlatformPasskeys();
      await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet(), overrides: [browser.asOverride], passkeys: passkeys);

      await tester.ensureVisible(find.byKey(const ValueKey('passkey-add')));
      await tester.tap(find.byKey(const ValueKey('passkey-add')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('account-proof-passkey')), findsOneWidget);

      await tester.ensureVisible(find.byKey(const ValueKey('passkey-make')));
      await tester.tap(find.byKey(const ValueKey('passkey-make')));
      await tester.pumpAndSettle();

      expect(routes.count('POST /account/two-factor/proof/webauthn/options'), 1);
      final body = routes.bodies['POST /account/passkeys']! as Map<String, Object?>;
      expect(body['proof'], {'webauthn': passkeys.expectedCredential});
      // The proof challenge is fetched after the new credential options, right before sending the request
      expect(
        routes.calls.indexOf('POST /account/two-factor/proof/webauthn/options'),
        greaterThan(routes.calls.indexOf('POST /account/passkeys/options')),
      );
    });

    // An account with no password and no step, which the server may refuse to add its first passkey to
    AccountRoutes nothingToProve() => addRoutes()..on('GET /account/profile', profileJson({'hasPassword': false}));

    Future<void> addWithoutProof(WidgetTester tester, AccountRoutes routes) async {
      final browser = FakeConnectorBrowser((page) => {'credential': newCredentialJson()});
      await openAccountWidget(tester, routes, () => const KemlockPasskeysSheet(), overrides: [browser.asOverride]);
      await tester.tap(find.byKey(const ValueKey('passkey-add')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('passkey-make')));
      await tester.tap(find.byKey(const ValueKey('passkey-make')));
      await tester.pumpAndSettle();
    }

    testWidgets('an old session is told to sign in again to add the first passkey, by the server’s slug', (tester) async {
      final routes = nothingToProve()..on('POST /account/passkeys', problemResponse(403, 'sign-in-again'));
      await addWithoutProof(tester, routes);

      expect(find.textContaining(t('kemlock.acct.problem.signInAgain')), findsOneWidget);
    });

    testWidgets('the same refusal in words only is told the same', (tester) async {
      final routes = nothingToProve()
        ..on(
          'POST /account/passkeys',
          http.Response(
            jsonEncode({
              'type': 'urn:kemlock:problem:invalid-request',
              'title': 'invalid',
              'status': 400,
              'detail': 'sign in again to add the first passkey: this session is not fresh',
            }),
            400,
            headers: {'content-type': 'application/problem+json'},
          ),
        );
      await addWithoutProof(tester, routes);

      expect(find.textContaining(t('kemlock.acct.problem.signInAgain')), findsOneWidget);
    });

    testWidgets('an account with nothing to prove it with is told to add a passkey first, by slug or by words', (tester) async {
      final routes = nothingToProve()..on('POST /account/passkeys', problemResponse(400, 'add-passkey-first'));
      await addWithoutProof(tester, routes);
      expect(find.textContaining(t('kemlock.acct.problem.addPasskeyFirst')), findsOneWidget);
    });

    testWidgets('the words of that refusal, with no slug, are told the same', (tester) async {
      final routes = nothingToProve()
        ..on(
          'POST /account/passkeys',
          http.Response(
            jsonEncode({
              'type': 'urn:kemlock:problem:invalid-request',
              'title': 'invalid',
              'status': 400,
              'detail': 'this account has nothing to prove it with yet: add a passkey first',
            }),
            400,
            headers: {'content-type': 'application/problem+json'},
          ),
        );
      await addWithoutProof(tester, routes);
      expect(find.textContaining(t('kemlock.acct.problem.addPasskeyFirst')), findsOneWidget);
    });
  });
}
