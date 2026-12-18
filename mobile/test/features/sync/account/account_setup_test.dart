// The sync sheet's first steps with the account features: the Secret Key an account asks for at sign-in, and making an account.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kemlock/crypto/account/secret_key.dart';
import 'package:kemlock/features/sync/kemlock_flow.dart';
import 'package:kemlock/features/sync/sync_sheet.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/platform/device_keys.dart';
import 'package:kemlock/platform/push.dart';
import 'package:material_ui/material_ui.dart' show TextField, ValueKey;

import '../../../fakes/fake_device_keys.dart';
import '../../../fakes/fake_push_tokens.dart';
import '../../../helpers/test_app.dart';
import '../kemlock/fake_kemlock_accounts.dart';
import '../sync_screen_kit.dart';
import 'account_kit.dart';

const _password = 'correct horse battery staple';
const _address = 'https://kem.example.com';

Future<SyncSheetKit> _open(WidgetTester tester, FakeKemlockAccountServer server) async {
  final kit = SyncSheetKit();
  await kit.pump(
    tester,
    showSyncSheet,
    clock: DateTime.now,
    overrides: [
      pushTokensProvider.overrideWithValue(FakePushTokens.none()),
      kemlockClientFactoryProvider.overrideWithValue((pin) => server.client),
      deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
      kemlockSetupPartsProvider.overrideWithValue(
        KmSetupParts(opaque: FakeKmOpaque(), deviceName: 'Kemlock on Pixel 9', deviceKind: 'kemlock-android', argon2: cheapArgon2),
      ),
    ],
  );
  await kit.open(tester);
  await tester.tap(find.text(t('sync.where.kemlock')));
  await tester.pumpAndSettle();
  return kit;
}

Future<void> _connect(WidgetTester tester) async {
  await tester.enterText(field(t('kemlock.field.server')), _address);
  await tester.enterText(field(t('kemlock.field.email')), accountEmail);
  await tester.pump();
  await tapButton(tester, t('kemlock.continue'));
}

void main() {
  setUpAll(makeAccountOwner);

  group('an account that uses a Secret Key', () {
    Future<FakeKemlockAccountServer> signInAsksForTheKey(WidgetTester tester) async {
      final server = FakeKemlockAccountServer(userId: accountUserId)..secretKeyVersion = 1;
      await server.registerOpaque(_password, accountOwner);
      await _open(tester, server);
      await _connect(tester);
      await tester.enterText(field(t('kemlock.field.password')), _password);
      await tester.pump();
      await tapButton(tester, t('kemlock.signIn'));
      return server;
    }

    testWidgets('asks for it after the password, typed or scanned, and sends nothing derived from the password yet', (tester) async {
      final server = await signInAsksForTheKey(tester);

      expect(find.text(t('kemlock.signin.secretKeyRequired')), findsOneWidget);
      expect(find.byKey(const ValueKey('secret-key-scan')), findsOneWidget);
      expect(find.byKey(const ValueKey('secret-key-field')), findsOneWidget);
      expect(server.opaqueStarts, 0, reason: 'the sign-in stopped before OPAQUE');
      for (final request in server.requests) {
        expect(request.body, isNot(contains(_password)));
      }
    });

    testWidgets('a key that is not one says what is wrong, and the continue button waits for text', (tester) async {
      await signInAsksForTheKey(tester);
      expect(button(tester, t('kemlock.signIn')).onPressed, isNull);

      await tester.enterText(find.byKey(const ValueKey('secret-key-field')), 'not a key');
      await tester.pump();
      await tapButton(tester, t('kemlock.signIn'));

      expect(find.text(t('kemlock.acct.secretKey.problem.format')), findsOneWidget);
    });

    testWidgets('a key of the other version than the account has is refused', (tester) async {
      await signInAsksForTheKey(tester);

      await tester.enterText(find.byKey(const ValueKey('secret-key-field')), KmSecretKeyV2.generate().format());
      await tester.pump();
      await tapButton(tester, t('kemlock.signIn'));

      expect(find.text(t('kemlock.acct.secretKey.problem.version')), findsOneWidget);
      expect(find.text(t('kemlock.signin.secretKeyRequired')), findsOneWidget);
    });

    testWidgets('a typo in the key is caught by its check', (tester) async {
      await signInAsksForTheKey(tester);
      final good = KmSecretKey.generate().format();
      // One character inside the first group, which no padding rule constrains
      final typo = '${good.substring(0, 6)}${good[6] == '2' ? '3' : '2'}${good.substring(7)}';

      await tester.enterText(find.byKey(const ValueKey('secret-key-field')), typo);
      await tester.pump();
      await tapButton(tester, t('kemlock.signIn'));

      expect(find.text(t('kemlock.acct.secretKey.problem.checksum')), findsOneWidget);
    });
  });

  group('making an account', () {
    FakeKemlockAccountServer registering(AccountRoutes routes) => FakeKemlockAccountServer(userId: accountUserId)..respond = routes.respond;

    Future<void> openSignUp(WidgetTester tester, AccountRoutes routes) async {
      await _open(tester, registering(routes));
      await tester.enterText(field(t('kemlock.field.server')), _address);
      await tester.enterText(field(t('kemlock.field.email')), accountEmail);
      await tester.pump();
      await tapButton(tester, t('kemlock.acct.register.entry'));
    }

    testWidgets('the entry waits for a server address', (tester) async {
      await _open(tester, registering(AccountRoutes()));

      expect(button(tester, t('kemlock.acct.register.entry')).onPressed, isNull);
    });

    testWidgets('a server with sign-ups closed asks for the invitation token', (tester) async {
      final routes = AccountRoutes()..on('GET /config', {'signupsAllowed': false});
      await openSignUp(tester, routes);

      expect(find.text(t('kemlock.acct.register.closed')), findsOneWidget);
      expect(find.byKey(const ValueKey('signup-invite')), findsOneWidget);
      expect(button(tester, t('kemlock.acct.register.create')).onPressed, isNull);
    });

    testWidgets('an open server takes no token, and the password is checked on the phone', (tester) async {
      final routes = AccountRoutes()..on('GET /config', {'signupsAllowed': true});
      await openSignUp(tester, routes);

      expect(find.byKey(const ValueKey('signup-invite')), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('signup-password')), 'short');
      await tester.enterText(find.byKey(const ValueKey('signup-again')), 'short');
      await tester.pump();
      expect(find.byKey(const ValueKey('signup-problem')), findsOneWidget);
      expect(button(tester, t('kemlock.acct.register.create')).onPressed, isNull);

      await tester.enterText(find.byKey(const ValueKey('signup-password')), _password);
      await tester.enterText(find.byKey(const ValueKey('signup-again')), _password);
      await tester.pump();
      expect(button(tester, t('kemlock.acct.register.create')).onPressed, isNotNull);
    });

    testWidgets('registers over OPAQUE, never sends the password, and says to open the mailed link', (tester) async {
      final routes = AccountRoutes()
        ..on('GET /config', {'signupsAllowed': true})
        ..on('POST /accounts/register/start', {'response': base64Url.encode(List.filled(32, 7)).replaceAll('=', '')})
        ..on('POST /accounts/register/finish', {'userId': accountUserId, 'admin': false, 'emailConfirmationRequired': true})
        ..on('POST /accounts/confirm-email/resend', <String, Object?>{});
      await openSignUp(tester, routes);
      await tester.enterText(find.byKey(const ValueKey('signup-password')), _password);
      await tester.enterText(find.byKey(const ValueKey('signup-again')), _password);
      await tester.pump();

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('signup-create')));
        for (var i = 0; i < 600 && routes.count('POST /accounts/register/finish') == 0; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      await tester.pumpAndSettle();

      expect(routes.bodies['POST /accounts/register/start'], containsPair('email', accountEmail));
      expect(jsonEncode(routes.bodies), isNot(contains(_password)));
      expect(find.text(t('kemlock.acct.register.confirmMail', {'email': accountEmail})), findsOneWidget);

      await tapButton(tester, t('kemlock.acct.register.resend'));
      expect(routes.bodies['POST /accounts/confirm-email/resend'], {'email': accountEmail});

      await tapButton(tester, t('kemlock.acct.register.toSignIn'));
      expect(find.text(t('kemlock.field.server')), findsOneWidget);
      expect(
        tester.widget<TextField>(field(t('kemlock.field.email'))).controller!.text,
        accountEmail,
        reason: 'the address is carried back',
      );
    });

    testWidgets('an address that has an account says so', (tester) async {
      final routes = AccountRoutes()
        ..on('GET /config', {'signupsAllowed': true})
        ..on(
          'POST /accounts/register/start',
          (_) => http.Response(
            jsonEncode({'type': 'urn:kemlock:problem:conflict', 'status': 409}),
            409,
            headers: {'content-type': 'application/problem+json'},
          ),
        );
      await openSignUp(tester, routes);
      await tester.enterText(find.byKey(const ValueKey('signup-password')), _password);
      await tester.enterText(find.byKey(const ValueKey('signup-again')), _password);
      await tester.pump();

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('signup-create')));
        for (var i = 0; i < 600 && routes.count('POST /accounts/register/start') == 0; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        // The request is counted as it starts: the answer, and the sheet leaving its busy state, need real time too, or the
        // progress bar the pump below finds never stops
        await Future<void>.delayed(const Duration(milliseconds: 250));
      });
      await tester.pumpAndSettle();

      expect(find.text(t('kemlock.acct.register.problem.accountExists')), findsOneWidget);
    });
  });
}
