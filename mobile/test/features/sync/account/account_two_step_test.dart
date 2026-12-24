// Two-step management: the steps the account has, turning the authenticator on with its QR and a code, and what the sheet
// says of the second steps the server no longer supports.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kemlock/crypto/account/argon2id.dart';
import 'package:kemlock/crypto/account/encoding.dart';
import 'package:kemlock/features/sync/account/account_two_step.dart';
import 'package:kemlock/platform/secret_selection.dart';
import 'package:material_ui/material_ui.dart' show ButtonStyleButton, SelectableText, TextField, ValueKey;
import 'package:qr_flutter/qr_flutter.dart';

import '../../../helpers/test_app.dart';
import '../kemlock/fake_kemlock_accounts.dart';
import '../sync_screen_kit.dart';
import 'account_kit.dart';

AccountRoutes _routes({List<Map<String, Object?>> methods = const [], bool recovery = false}) => AccountRoutes()
  ..on('GET /account/two-step', {'methods': methods, 'recoveryCodes': recovery})
  ..on('GET /account/two-step/setup', {'emailOffered': true});

Future<void> _enterPassword(WidgetTester tester, [String password = 'the password']) async {
  final field = find.byKey(const ValueKey('account-proof-password'));
  await tester.ensureVisible(field);
  await tester.enterText(field, password);
  await tester.pump();
}

void main() {
  setUpAll(makeAccountOwner);

  test('an authenticator secret is shown in groups of four', () {
    expect(groupSecret('JBSWY3DPEHPK3PXP'), 'JBSW Y3DP EHPK 3PXP');
  });

  testWidgets('lists each step with whether it is on', (tester) async {
    final routes = _routes(
      methods: [
        {'method': 'totp', 'enabled': true},
        {'method': 'email', 'enabled': false},
      ],
    );
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    expect(find.byKey(const ValueKey('twostep-totp-off')), findsOneWidget);
    expect(find.byKey(const ValueKey('twostep-email-on')), findsOneWidget);
    expect(find.byKey(const ValueKey('twostep-totp-on')), findsNothing);
  });

  testWidgets('turning the authenticator on shows its QR and secret, and a code with the master password proved again confirms it', (
    tester,
  ) async {
    final routes = _routes()
      ..on('POST /account/two-factor/totp', {'secret': 'JBSWY3DPEHPK3PXP', 'uri': 'otpauth://totp/Kemlock:me?secret=JBSWY3DPEHPK3PXP'})
      ..on('POST /account/two-factor/totp/confirm', <String, Object?>{});
    final finalization = await answerPasswordProof(routes);
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    await tester.tap(find.byKey(const ValueKey('twostep-totp-on')));
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.text('JBSW Y3DP EHPK 3PXP'), findsOneWidget);
    expect(button(tester, t('kemlock.acct.twoStep.confirm')).onPressed, isNull);

    await tester.enterText(find.byKey(const ValueKey('twostep-code')), '123456');
    await tester.pump();
    expect(button(tester, t('kemlock.acct.twoStep.confirm')).onPressed, isNull, reason: 'a proof is always asked');
    await _enterPassword(tester);
    await tapButton(tester, t('kemlock.acct.twoStep.confirm'));

    expect(routes.bodies['POST /account/two-factor/totp/confirm'], {
      'code': '123456',
      'proof': {
        'password': {'loginState': 'LS', 'finalization': finalization},
      },
    });
    expect(find.text(t('kemlock.acct.twoStep.totpOn')), findsOneWidget);
  });

  testWidgets('turning the authenticator on beside another step asks for a code of it, never the password', (tester) async {
    final routes =
        _routes(
            methods: [
              {'method': 'email', 'enabled': true},
            ],
          )
          ..on('POST /account/two-factor/totp', {'secret': 'JBSWY3DPEHPK3PXP', 'uri': 'otpauth://totp/Kemlock:me?secret=JBSWY3DPEHPK3PXP'})
          ..on('POST /account/two-factor/totp/confirm', <String, Object?>{});
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    await tester.tap(find.byKey(const ValueKey('twostep-totp-on')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('account-proof-password')), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('twostep-code')), '123456');
    await tester.enterText(find.byKey(const ValueKey('account-proof')), '654321');
    await tester.pump();
    await tapButton(tester, t('kemlock.acct.twoStep.confirm'));

    expect(routes.bodies['POST /account/two-factor/totp/confirm'], {'code': '123456', 'proof': '654321'});
    expect(routes.count('POST /auth/opaque/start'), 0);
  });

  testWidgets('a wrong code while turning the authenticator on is not called a wrong email or password', (tester) async {
    final routes = _routes()
      ..on('POST /account/two-factor/totp', {'secret': 'JBSWY3DPEHPK3PXP', 'uri': 'otpauth://totp/Kemlock:me?secret=JBSWY3DPEHPK3PXP'})
      ..on(
        'POST /account/two-factor/totp/confirm',
        http.Response(
          jsonEncode({'type': 'urn:kemlock:problem:unauthorized', 'title': 'unauthorized', 'status': 401}),
          401,
          headers: {'content-type': 'application/problem+json'},
        ),
      );
    await answerPasswordProof(routes);
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    await tester.tap(find.byKey(const ValueKey('twostep-totp-on')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('twostep-code')), '000000');
    await _enterPassword(tester);
    await tapButton(tester, t('kemlock.acct.twoStep.confirm'));

    expect(find.text(t('kemlock.acct.problem.notAccepted')), findsOneWidget);
    expect(find.text(t('kemlock.signin.wrongPassword')), findsNothing);
  });

  testWidgets('a server that answers code-wrong has the code called wrong', (tester) async {
    final routes = _routes()
      ..on('POST /account/two-factor/totp', {'secret': 'JBSWY3DPEHPK3PXP', 'uri': 'otpauth://totp/Kemlock:me?secret=JBSWY3DPEHPK3PXP'})
      ..on(
        'POST /account/two-factor/totp/confirm',
        http.Response(
          jsonEncode({'type': 'urn:kemlock:problem:code-wrong', 'title': 'The code is wrong or has expired', 'status': 400}),
          400,
          headers: {'content-type': 'application/problem+json'},
        ),
      );
    await answerPasswordProof(routes);
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    await tester.tap(find.byKey(const ValueKey('twostep-totp-on')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('twostep-code')), '000000');
    await _enterPassword(tester);
    await tapButton(tester, t('kemlock.acct.twoStep.confirm'));

    expect(find.text(t('kemlock.acct.problem.codeWrong')), findsOneWidget);
    expect(find.text(t('kemlock.signin.wrongPassword')), findsNothing);
  });

  testWidgets('a proof the server refuses is said in plain words', (tester) async {
    final routes = _routes()
      ..on('POST /account/two-factor/totp', {'secret': 'JBSWY3DPEHPK3PXP', 'uri': 'otpauth://totp/Kemlock:me?secret=JBSWY3DPEHPK3PXP'})
      ..on(
        'POST /account/two-factor/totp/confirm',
        http.Response(
          jsonEncode({
            'type': 'urn:kemlock:problem:invalid-request',
            'title': 'invalid',
            'status': 400,
            'detail': 'the login state was already used',
          }),
          400,
          headers: {'content-type': 'application/problem+json'},
        ),
      );
    await answerPasswordProof(routes);
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    await tester.tap(find.byKey(const ValueKey('twostep-totp-on')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('twostep-code')), '123456');
    await _enterPassword(tester);
    await tapButton(tester, t('kemlock.acct.twoStep.confirm'));

    expect(find.text(t('kemlock.acct.problem.proofExpired')), findsOneWidget);
    expect(find.byKey(const ValueKey('account-proof-password')), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('account-proof-password'))).controller?.text,
      isEmpty,
      reason: 'the password is not kept',
    );
  });

  testWidgets('turning the email step on sends the address, its mailed code and a proof of its own', (tester) async {
    final routes = _routes()
      ..on('POST /account/two-factor/email', <String, Object?>{})
      ..on('POST /account/two-factor/email/confirm', <String, Object?>{});
    final finalization = await answerPasswordProof(routes);
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    await tester.tap(find.byKey(const ValueKey('twostep-email-on')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('twostep-email-send')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('twostep-code')), '482913');
    await _enterPassword(tester);
    await tapButton(tester, t('kemlock.acct.twoStep.confirm'));

    expect(routes.bodies['POST /account/two-factor/email/confirm'], {
      'address': accountEmail,
      'code': '482913',
      'proof': {
        'password': {'loginState': 'LS', 'finalization': finalization},
      },
    });
    expect(find.text(t('kemlock.acct.twoStep.emailOn')), findsOneWidget);
  });

  group('an account with nothing to prove it with', () {
    AccountRoutes noProof({int passkeys = 0}) => _routes()
      ..on('GET /account/profile', profileJson({'hasPassword': false}))
      ..on('GET /account/passkeys', {
        'passkeys': [
          for (var i = 0; i < passkeys; i++) {'id': 'pk-$i', 'name': 'Pixel', 'prf': false},
        ],
      });

    testWidgets('is told to add a passkey first, and cannot add a step or a key', (tester) async {
      await openAccountWidget(tester, noProof(), () => const KemlockTwoStepSheet());

      expect(find.byKey(const ValueKey('twostep-add-passkey-first')), findsOneWidget);
      expect(find.text(t('kemlock.acct.twoStep.addPasskeyFirst')), findsOneWidget);
      for (final key in ['twostep-totp-on', 'twostep-email-on', 'twostep-key-add']) {
        final button = find.byKey(ValueKey(key));
        await tester.ensureVisible(button);
        expect(tester.widget<ButtonStyleButton>(button).onPressed, isNull, reason: key);
      }
    });

    testWidgets('with a passkey it can prove with, the actions are offered', (tester) async {
      await openAccountWidget(tester, noProof(passkeys: 1), () => const KemlockTwoStepSheet());

      expect(find.byKey(const ValueKey('twostep-add-passkey-first')), findsNothing);
      final button = find.byKey(const ValueKey('twostep-totp-on'));
      await tester.ensureVisible(button);
      expect(tester.widget<ButtonStyleButton>(button).onPressed, isNotNull);
    });

    testWidgets('a passkey-only account sees proof fields when turning on TOTP and sends a passkey proof', (tester) async {
      final routes = noProof(passkeys: 1)
        ..on('POST /account/two-factor/totp', {'secret': 'JBSWY3DPEHPK3PXP', 'uri': 'otpauth://totp/Kemlock:me?secret=JBSWY3DPEHPK3PXP'})
        ..on('POST /account/two-factor/totp/confirm', <String, Object?>{});
      answerPasskeyProofOptions(routes);
      final passkeys = FakePlatformPasskeys();
      await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet(), passkeys: passkeys);

      await tester.tap(find.byKey(const ValueKey('twostep-totp-on')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('account-proof-password')), findsNothing);
      expect(find.byKey(const ValueKey('account-proof-passkey')), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('twostep-code')), '123456');
      await tester.pump();
      await tapButton(tester, t('kemlock.acct.twoStep.confirm'));

      expect(routes.count('POST /account/two-factor/proof/webauthn/options'), 1);
      expect(routes.bodies['POST /account/two-factor/totp/confirm'], {
        'code': '123456',
        'proof': {'webauthn': passkeys.expectedCredential},
      });
      expect(find.text(t('kemlock.acct.twoStep.totpOn')), findsOneWidget);
    });

    testWidgets('a passkey-only account is offered a mailed code for the recovery code, never the master password', (tester) async {
      final routes = noProof(passkeys: 1)
        ..on('POST /account/two-factor/proof', <String, Object?>{})
        ..on('POST /account/two-factor/recovery-code', {'code': 'WXYZ-1234'});
      await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

      await tester.ensureVisible(find.byKey(const ValueKey('twostep-recovery')));
      await tester.tap(find.byKey(const ValueKey('twostep-recovery')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('twostep-password')), findsNothing);
      expect(find.byKey(const ValueKey('account-proof')), findsOneWidget);
      expect(find.byKey(const ValueKey('account-proof-send')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('account-proof-send')));
      await tester.pumpAndSettle();
      expect(routes.count('POST /account/two-factor/proof'), 1);

      await tester.enterText(find.byKey(const ValueKey('account-proof')), '654321');
      await tester.pump();
      await tapButton(tester, t('kemlock.continue'));

      expect(routes.bodies['POST /account/two-factor/recovery-code'], {'proof': '654321'});
      expect(find.byKey(const ValueKey('twostep-recovery-code')), findsOneWidget);
    });

    testWidgets('an account with a password is never held back by the hint', (tester) async {
      await openAccountWidget(tester, _routes()..on('GET /account/passkeys', {'passkeys': <Object?>[]}), () => const KemlockTwoStepSheet());

      expect(find.byKey(const ValueKey('twostep-add-passkey-first')), findsNothing);
    });
  });

  testWidgets('a step the server no longer supports is named, never offered', (tester) async {
    final routes = _routes(
      methods: [
        {'method': 'duo', 'enabled': true},
        {'method': 'yubikey', 'enabled': true},
      ],
    );
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    expect(find.text(t('kemlock.acct.twoStep.unsupported', {'methods': 'duo, yubikey'})), findsOneWidget);
    expect(find.byKey(const ValueKey('twostep-duo-on')), findsNothing);
  });

  testWidgets('turning a step off asks for a fresh code first and sends it with the request', (tester) async {
    final routes = _routes(
      methods: [
        {'method': 'totp', 'enabled': true},
      ],
    )..on('DELETE /account/two-factor/totp', <String, Object?>{});
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    await tester.tap(find.byKey(const ValueKey('twostep-totp-off')));
    await tester.pumpAndSettle();
    expect(routes.count('DELETE /account/two-factor/totp'), 0, reason: 'the code comes first');

    await tester.enterText(find.byKey(const ValueKey('account-proof')), '654321');
    await tester.pump();
    await tapButton(tester, t('kemlock.continue'));

    expect(routes.bodies['DELETE /account/two-factor/totp'], {'proof': '654321'});
  });

  testWidgets('turning a step off can also prove with a passkey', (tester) async {
    final routes =
        _routes(
            methods: [
              {'method': 'totp', 'enabled': true},
            ],
          )
          ..on('GET /account/passkeys', {
            'passkeys': [
              {'id': 'pk-1', 'name': 'Pixel', 'prf': true},
            ],
          })
          ..on('DELETE /account/two-factor/totp', <String, Object?>{});
    answerPasskeyProofOptions(routes);
    final passkeys = FakePlatformPasskeys();
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet(), passkeys: passkeys);

    await tester.tap(find.byKey(const ValueKey('twostep-totp-off')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('account-proof-use-passkey')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('account-proof-passkey')), findsOneWidget);

    await tapButton(tester, t('kemlock.continue'));

    expect(routes.count('POST /account/two-factor/proof/webauthn/options'), 1);
    expect(routes.bodies['DELETE /account/two-factor/totp'], {
      'proof': {'webauthn': passkeys.expectedCredential},
    });
    expect(find.text(t('kemlock.acct.twoStep.turnedOff')), findsOneWidget);
  });

  group('adding a security key on the server\'s page', () {
    AccountRoutes keyRoutes({bool twoStepOn = false}) =>
        _routes(
            methods: [
              if (twoStepOn) {'method': 'totp', 'enabled': true},
            ],
          )
          ..on('POST /account/two-factor/webauthn', {
            'options': {
              'challenge': 'Y2g',
              'rp': {'name': 'Klavidor'},
            },
          })
          ..on('POST /account/two-factor/webauthn/confirm', {
            'keys': [
              {'id': 1, 'name': 'Desk key'},
            ],
          });

    Future<void> openKeyForm(WidgetTester tester) async {
      await tester.ensureVisible(find.byKey(const ValueKey('twostep-key-add')));
      await tester.tap(find.byKey(const ValueKey('twostep-key-add')));
      await tester.pumpAndSettle();
    }

    testWidgets('asks the page for a credential without a PRF, confirms it with its name and the password proved after the touch', (
      tester,
    ) async {
      final routes = keyRoutes();
      final finalization = await answerPasswordProof(routes);
      final browser = FakeConnectorBrowser((page) => {'credential': newCredentialJson('key-1')});
      await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet(), overrides: [browser.asOverride]);

      await openKeyForm(tester);
      await tester.enterText(find.byKey(const ValueKey('twostep-key-name')), 'Desk key');
      await tester.pump();
      expect(button(tester, t('kemlock.acct.twoStep.addKeyMake')).onPressed, isNull, reason: 'a proof is always asked');
      await _enterPassword(tester);
      await tester.tap(find.byKey(const ValueKey('twostep-key-make')));
      await tester.pumpAndSettle();

      final params = Uri.splitQueryString(browser.opened.single.fragment);
      expect(browser.opened.single.path, '/kem/v1/webauthn');
      expect(params['mode'], 'create');
      expect(params['prf'], '0', reason: 'a security key is a second step, not a way to open the vault');
      expect(params['redirect'], 'kemlock://sso');
      final body = routes.bodies['POST /account/two-factor/webauthn/confirm']! as Map<String, Object?>;
      expect(body['name'], 'Desk key');
      expect((body['credential']! as Map<String, Object?>)['id'], 'key-1');
      expect(body['proof'], {
        'password': {'loginState': 'LS', 'finalization': finalization},
      });
      // Checked before the key is touched, proved again after
      final logins = [
        for (final (i, call) in routes.calls.indexed)
          if (call == 'POST /auth/opaque/start') i,
      ];
      final options = routes.calls.indexOf('POST /account/two-factor/webauthn');
      expect(logins, hasLength(2));
      expect(logins.first, lessThan(options));
      expect(logins.last, greaterThan(options));
      expect(find.text(t('kemlock.acct.twoStep.keyAdded')), findsOneWidget);
    });

    testWidgets('a dismissed prompt confirms nothing', (tester) async {
      final routes = keyRoutes();
      await answerPasswordProof(routes);
      final browser = FakeConnectorBrowser((page) => null);
      await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet(), overrides: [browser.asOverride]);

      await openKeyForm(tester);
      await _enterPassword(tester);
      await tester.tap(find.byKey(const ValueKey('twostep-key-make')));
      await tester.pumpAndSettle();

      expect(routes.count('POST /account/two-factor/webauthn/confirm'), 0);
      expect(
        routes.count('POST /auth/opaque/start'),
        1,
        reason: 'the password was checked first; no proof is made for a prompt that was dismissed',
      );
      expect(find.text(t('kemlock.acct.twoStep.keyAdded')), findsNothing);
    });

    testWidgets('a wrong password is found before the key is asked for', (tester) async {
      final routes = keyRoutes();
      await answerPasswordProof(routes);
      final browser = FakeConnectorBrowser((page) => {'credential': newCredentialJson('key-1')});
      await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet(), overrides: [browser.asOverride]);

      await openKeyForm(tester);
      await _enterPassword(tester, 'not the password');
      await tester.tap(find.byKey(const ValueKey('twostep-key-make')));
      await tester.pumpAndSettle();

      expect(find.text(t('kemlock.acct.problem.wrongPassword')), findsOneWidget);
      expect(browser.opened, isEmpty);
      expect(routes.count('POST /account/two-factor/webauthn'), 0);
    });

    testWidgets('a page that answers with an error says what went wrong', (tester) async {
      final routes = keyRoutes();
      await answerPasswordProof(routes);
      final browser = FakeConnectorBrowser((page) => {'error': 'unavailable'});
      await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet(), overrides: [browser.asOverride]);

      await openKeyForm(tester);
      await _enterPassword(tester);
      await tester.tap(find.byKey(const ValueKey('twostep-key-make')));
      await tester.pumpAndSettle();

      expect(find.text(t('kemlock.acct.webauthn.problem.unavailable')), findsOneWidget);
      expect(routes.count('POST /account/two-factor/webauthn/confirm'), 0);
    });

    testWidgets('with a step already on, the make button waits for the code and sends it', (tester) async {
      final routes = keyRoutes(twoStepOn: true);
      final browser = FakeConnectorBrowser((page) => {'credential': newCredentialJson('key-2')});
      await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet(), overrides: [browser.asOverride]);

      await openKeyForm(tester);
      expect(button(tester, t('kemlock.acct.twoStep.addKeyMake')).onPressed, isNull);
      await tester.enterText(find.byKey(const ValueKey('account-proof')), '654321');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('twostep-key-make')));
      await tester.pumpAndSettle();

      expect((routes.bodies['POST /account/two-factor/webauthn/confirm']! as Map<String, Object?>)['proof'], '654321');
    });
  });

  testWidgets('the recovery code of an account with no step on asks for the master password, and sends it as the proof (M3)', (
    tester,
  ) async {
    final record = FakeKmOpaque.record(await deriveMasterKey('the password', fakeSalt, runner: cheapArgon2));
    final routes = _routes()
      ..on('GET /account/profile', profileJson())
      ..on('POST /auth/prelogin', {
        'kdf': {'memoryKib': 65536, 'iterations': 3, 'parallelism': 4, 'salt': b64urlEncode(fakeSalt)},
        'secretKeyVersion': 0,
        'authProtocolVersion': 1,
      })
      ..on('POST /auth/opaque/start', {'response': b64urlEncode(FakeKmOpaque.response(record)), 'loginState': 'LS'})
      ..on('POST /account/two-factor/recovery-code', {'code': 'ABCD-EFGH'});
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    await tester.ensureVisible(find.byKey(const ValueKey('twostep-recovery')));
    await tester.tap(find.byKey(const ValueKey('twostep-recovery')));
    await tester.pumpAndSettle();
    expect(find.text(t('kemlock.acct.twoStep.recoveryPasswordBody')), findsOneWidget);
    expect(routes.count('POST /account/two-factor/recovery-code'), 0, reason: 'the server is not asked without a proof');
    expect(button(tester, t('kemlock.continue')).onPressed, isNull);

    await tester.enterText(find.byKey(const ValueKey('twostep-password')), 'the password');
    await tester.pump();
    await tapButton(tester, t('kemlock.continue'));

    expect(routes.bodies['POST /account/two-factor/recovery-code'], {
      'proof': {
        'password': {'loginState': 'LS', 'finalization': b64urlEncode(FakeKmOpaque.finalization(record))},
      },
    });
    expect(find.byKey(const ValueKey('twostep-recovery-code')), findsOneWidget);
  });

  testWidgets('with a step on the recovery code still asks for a code of it', (tester) async {
    final routes = _routes(
      methods: [
        {'method': 'totp', 'enabled': true},
      ],
      recovery: true,
    )..on('POST /account/two-factor/recovery-code', {'code': 'ABCD-EFGH'});
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    await tester.ensureVisible(find.byKey(const ValueKey('twostep-recovery')));
    await tester.tap(find.byKey(const ValueKey('twostep-recovery')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('twostep-password')), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('account-proof')), '123456');
    await tester.pump();
    await tapButton(tester, t('kemlock.continue'));
    expect(routes.bodies['POST /account/two-factor/recovery-code'], {'proof': '123456'});
  });

  testWidgets('the authenticator secret and recovery code route selection through the secret clipboard', (tester) async {
    final routes =
        _routes(
            methods: [
              {'method': 'email', 'enabled': true},
            ],
            recovery: true,
          )
          ..on('POST /account/two-factor/totp', {'secret': 'JBSWY3DPEHPK3PXP', 'uri': 'otpauth://totp/Kemlock:me?secret=JBSWY3DPEHPK3PXP'})
          ..on('POST /account/two-factor/recovery-code', {'code': 'ABCD-EFGH'});
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    await tester.tap(find.byKey(const ValueKey('twostep-totp-on')));
    await tester.pumpAndSettle();
    final secret = find.widgetWithText(SelectableText, 'JBSW Y3DP EHPK 3PXP');
    expect(find.ancestor(of: secret, matching: find.byType(SecretSelection)), findsOneWidget);
    expect(tester.widget<SelectableText>(secret).contextMenuBuilder, secretTextMenu);

    await tapButton(tester, t('kemlock.back'));
    await tester.ensureVisible(find.byKey(const ValueKey('twostep-recovery')));
    await tester.tap(find.byKey(const ValueKey('twostep-recovery')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('account-proof')), '123456');
    await tester.pump();
    await tapButton(tester, t('kemlock.continue'));

    final recovery = find.byKey(const ValueKey('twostep-recovery-code'));
    expect(find.ancestor(of: recovery, matching: find.byType(SecretSelection)), findsOneWidget);
    expect(tester.widget<SelectableText>(recovery).contextMenuBuilder, secretTextMenu);
  });
}
