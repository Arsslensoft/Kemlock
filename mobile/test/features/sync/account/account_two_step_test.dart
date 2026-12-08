// Two-step management: the steps the account has, turning the authenticator on with its QR and a code, and what the sheet
// says of the second steps the server no longer supports.
import 'package:flutter/material.dart' show ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/account/account_two_step.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../helpers/test_app.dart';
import '../sync_screen_kit.dart';
import 'account_kit.dart';

AccountRoutes _routes({List<Map<String, Object?>> methods = const [], bool recovery = false}) => AccountRoutes()
  ..on('GET /account/two-step', {'methods': methods, 'recoveryCodes': recovery})
  ..on('GET /account/two-step/setup', {'emailOffered': true});

void main() {
  setUpAll(makeAccountOwner);

  test('an authenticator secret is shown in groups of four', () {
    expect(groupSecret('JBSWY3DPEHPK3PXP'), 'JBSW Y3DP EHPK 3PXP');
  });

  testWidgets('lists each step with whether it is on', (tester) async {
    final routes = _routes(methods: [
      {'method': 'totp', 'enabled': true},
      {'method': 'email', 'enabled': false},
    ]);
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    expect(find.byKey(const ValueKey('twostep-totp-off')), findsOneWidget);
    expect(find.byKey(const ValueKey('twostep-email-on')), findsOneWidget);
    expect(find.byKey(const ValueKey('twostep-totp-on')), findsNothing);
  });

  testWidgets('turning the authenticator on shows its QR and secret, and a code confirms it', (tester) async {
    final routes = _routes()
      ..on('POST /account/two-factor/totp', {'secret': 'JBSWY3DPEHPK3PXP', 'uri': 'otpauth://totp/Kemlock:me?secret=JBSWY3DPEHPK3PXP'})
      ..on('POST /account/two-factor/totp/confirm', <String, Object?>{});
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    await tester.tap(find.byKey(const ValueKey('twostep-totp-on')));
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.text('JBSW Y3DP EHPK 3PXP'), findsOneWidget);
    expect(button(tester, t('kemlock.acct.twoStep.confirm')).onPressed, isNull);

    await tester.enterText(find.byKey(const ValueKey('twostep-code')), '123456');
    await tester.pump();
    await tapButton(tester, t('kemlock.acct.twoStep.confirm'));

    expect(routes.bodies['POST /account/two-factor/totp/confirm'], {'code': '123456'});
    expect(find.text(t('kemlock.acct.twoStep.totpOn')), findsOneWidget);
  });

  testWidgets('a step the server no longer supports is named, never offered', (tester) async {
    final routes = _routes(methods: [
      {'method': 'duo', 'enabled': true},
      {'method': 'yubikey', 'enabled': true},
    ]);
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    expect(find.text(t('kemlock.acct.twoStep.unsupported', {'methods': 'duo, yubikey'})), findsOneWidget);
    expect(find.byKey(const ValueKey('twostep-duo-on')), findsNothing);
  });

  testWidgets('turning a step off asks for a fresh code first and sends it with the request', (tester) async {
    final routes = _routes(methods: [
      {'method': 'totp', 'enabled': true},
    ])..on('DELETE /account/two-factor/totp', <String, Object?>{});
    await openAccountWidget(tester, routes, () => const KemlockTwoStepSheet());

    await tester.tap(find.byKey(const ValueKey('twostep-totp-off')));
    await tester.pumpAndSettle();
    expect(routes.count('DELETE /account/two-factor/totp'), 0, reason: 'the code comes first');

    await tester.enterText(find.byKey(const ValueKey('account-proof')), '654321');
    await tester.pump();
    await tapButton(tester, t('kemlock.continue'));

    expect(routes.bodies['DELETE /account/two-factor/totp'], {'proof': '654321'});
  });
}
