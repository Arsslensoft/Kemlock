// Email breach monitoring: nothing is asked until the person taps Check; the proof of the address when the server wants it;
// the breaches shown in the account area and in the Security hub's breach area.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/account/account_email_breach.dart';
import 'package:material_ui/material_ui.dart' show ValueKey;

import '../../../helpers/test_app.dart';
import 'account_kit.dart';

Map<String, Object?> _breach(String name, String date) => {
  'name': name,
  'title': '$name leak',
  'domain': '${name.toLowerCase()}.example',
  'breachDate': date,
  'dataClasses': ['Email addresses', 'Passwords'],
  'isVerified': true,
};

AccountRoutes _routes({bool proofRequired = false, bool proven = true, bool enabled = true}) => AccountRoutes()
  ..on('GET /reports/config', {
    'breachedAccount': {'enabled': enabled, 'vaultEmails': false, 'proofRequired': proofRequired, 'proven': proven},
  });

void main() {
  setUpAll(makeAccountOwner);

  testWidgets('asks nothing until Check is tapped, then lists the breaches newest first', (tester) async {
    final routes = _routes()
      ..on('POST /reports/breached-account', {
        'breaches': [_breach('Old', '2019-01-01'), _breach('New', '2024-06-01')],
      });
    await openAccountWidget(tester, routes, () => const KemlockEmailBreachSheet(email: accountEmail));
    expect(routes.calls, isEmpty);

    await tester.tap(find.byKey(const ValueKey('breach-check')));
    await tester.pumpAndSettle();

    expect(routes.bodies['POST /reports/breached-account'], {'email': accountEmail});
    expect(find.text(t('kemlock.acct.breach.some', {'count': 2})), findsOneWidget);
    expect(tester.getTopLeft(find.text('New leak')).dy, lessThan(tester.getTopLeft(find.text('Old leak')).dy));
  });

  testWidgets('an email in no breach says so', (tester) async {
    final routes = _routes()..on('POST /reports/breached-account', {'breaches': <Object?>[]});
    await openAccountWidget(tester, routes, () => const KemlockEmailBreachSheet(email: accountEmail));

    await tester.tap(find.byKey(const ValueKey('breach-check')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('breach-none')), findsOneWidget);
  });

  testWidgets('a server whose operator left the lookup off says so, and offers nothing', (tester) async {
    final routes = _routes(enabled: false);
    await openAccountWidget(tester, routes, () => const KemlockEmailBreachSheet(email: accountEmail));

    await tester.tap(find.byKey(const ValueKey('breach-check')));
    await tester.pumpAndSettle();

    expect(find.text(t('kemlock.acct.breach.off')), findsOneWidget);
    expect(find.byKey(const ValueKey('breach-check')), findsNothing);
    expect(routes.count('POST /reports/breached-account'), 0);
  });

  testWidgets('an address that is not proven yet gets a mailed code, and the lookup runs once it is proven', (tester) async {
    final routes = _routes(proofRequired: true, proven: false)
      ..on('POST /reports/email-proof/start', <String, Object?>{})
      ..on('POST /reports/email-proof/finish', <String, Object?>{})
      ..on('POST /reports/breached-account', {
        'breaches': [_breach('New', '2024-06-01')],
      });
    await openAccountWidget(tester, routes, () => const KemlockEmailBreachSheet(email: accountEmail));

    await tester.tap(find.byKey(const ValueKey('breach-check')));
    await tester.pumpAndSettle();
    expect(routes.count('POST /reports/email-proof/start'), 1);
    expect(routes.count('POST /reports/breached-account'), 0, reason: 'the proof comes first');

    await tester.enterText(find.byKey(const ValueKey('breach-code')), ' 123456 ');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('breach-prove')));
    await tester.pumpAndSettle();

    expect(routes.bodies['POST /reports/email-proof/finish'], {'code': '123456'});
    expect(find.text('New leak'), findsOneWidget);
  });

  testWidgets('the Security hub part is not there without a Klavidor Server sign-in', (tester) async {
    await openAccountWidget(tester, _routes(), () => const EmailBreachSection(), signedIn: false);

    expect(find.byKey(const ValueKey('email-breach')), findsNothing);
  });

  testWidgets('the Security hub part shows the check for the signed-in account', (tester) async {
    await openAccountWidget(tester, _routes(), () => const EmailBreachSection());

    expect(find.byKey(const ValueKey('email-breach')), findsOneWidget);
    expect(find.text(t('kemlock.acct.breach.section')), findsOneWidget);
    expect(find.text(t('kemlock.acct.breach.body', {'email': accountEmail})), findsOneWidget);
  });
}
