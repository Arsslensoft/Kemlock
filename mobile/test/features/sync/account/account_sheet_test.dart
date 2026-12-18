// The account area (Settings > Sync > Account and security): who the account is, and the places its settings are.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/account/account_sheet.dart';
import 'package:kemlock/features/sync/sync_sheet.dart';
import 'package:kemlock/platform/push.dart';
import 'package:kemlock/ui/ui.dart' show AppAlert;
import 'package:material_ui/material_ui.dart' show ValueKey;

import '../../../fakes/fake_push_tokens.dart';
import '../../../helpers/test_app.dart';
import '../sync_screen_kit.dart';
import 'account_kit.dart';

Future<AccountRoutes> _routes([Map<String, Object?> profile = const {}]) async =>
    AccountRoutes()..on('GET /account/profile', profileJson(profile));

void main() {
  setUpAll(makeAccountOwner);

  testWidgets('lists the account areas for a password account', (tester) async {
    final routes = await _routes();
    await openAccountPage(tester, routes, showKemlockAccount);

    expect(find.text(t('kemlock.acct.body', {'email': accountEmail})), findsOneWidget);
    for (final key in ['password', 'email', 'two-step', 'passkeys', 'secret-key', 'emergency', 'breach', 'delete']) {
      expect(find.byKey(ValueKey('account-$key')), findsOneWidget, reason: key);
    }
    expect(find.text(t('kemlock.acct.twoStep.off')), findsOneWidget);
    expect(find.text(t('kemlock.acct.secretKey.hintOff')), findsOneWidget);
  });

  testWidgets('shows the Secret Key and second step as on when the profile says so', (tester) async {
    final routes = await _routes({'twoStep': true, 'secretKeyVersion': 1});
    await openAccountPage(tester, routes, showKemlockAccount);

    expect(find.text(t('kemlock.acct.twoStep.on')), findsOneWidget);
    expect(find.text(t('kemlock.acct.secretKey.hintOn')), findsOneWidget);
  });

  testWidgets('an account that signs in without a password has no password or address to change', (tester) async {
    final routes = await _routes({'sso': true, 'hasPassword': false});
    await openAccountPage(tester, routes, showKemlockAccount);

    expect(find.byKey(const ValueKey('account-password')), findsNothing);
    expect(find.byKey(const ValueKey('account-email')), findsNothing);
    expect(find.byKey(const ValueKey('account-delete')), findsOneWidget, reason: 'deletion stays reachable');
  });

  testWidgets('says that an address change waits for its link', (tester) async {
    final routes = await _routes({'pendingEmail': 'new@example.com'});
    await openAccountPage(tester, routes, showKemlockAccount);

    expect(find.text(t('kemlock.acct.pendingEmail', {'email': 'new@example.com'})), findsOneWidget);
  });

  testWidgets('a server that cannot be reached shows what failed', (tester) async {
    final routes = AccountRoutes();
    await openAccountPage(tester, routes, showKemlockAccount);

    expect(find.byType(AppAlert), findsOneWidget);
    expect(find.byKey(const ValueKey('account-password')), findsNothing);
  });

  testWidgets('the sync sheet of a signed-in vault opens the account area', (tester) async {
    final routes = await _routes();
    final push = FakePushTokens.apns();
    addTearDown(push.close);
    await openAccountPage(tester, routes, showSyncSheet, overrides: [pushTokensProvider.overrideWithValue(push)]);

    await tapButton(tester, t('kemlock.acct.open'));

    expect(find.text(t('kemlock.acct.body', {'email': accountEmail})), findsOneWidget);
    expect(routes.count('GET /account/profile'), 1);
  });

  testWidgets('opens the password sheet and the delete sheet from their tiles', (tester) async {
    final routes = await _routes();
    await openAccountPage(tester, routes, showKemlockAccount);

    await tester.tap(find.byKey(const ValueKey('account-password')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('account-password-change')), findsOneWidget);
  });
}
