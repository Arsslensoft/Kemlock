// Erasing the account: the four things the sheet asks before it sends anything (Google Play asks for deletion in the app).
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/account/account_delete.dart';
import 'package:kemlock/features/sync/kemlock/km_account_changes.dart';
import 'package:material_ui/material_ui.dart' show ValueKey;

import '../../../helpers/test_app.dart';
import '../sync_screen_kit.dart';
import 'account_kit.dart';

Future<void> _tick(WidgetTester tester) async {
  final box = find.byKey(const ValueKey('account-delete-understood'));
  await tester.ensureVisible(box);
  await tester.tap(box);
  await tester.pump();
}

void main() {
  setUpAll(makeAccountOwner);

  test('the address typed back counts in any case and with spaces around it', () {
    expect(confirmsEmail(' ME@Example.com ', 'me@example.com'), isTrue);
    expect(confirmsEmail('someone@example.com', 'me@example.com'), isFalse);
    expect(confirmsEmail('', ''), isFalse);
  });

  testWidgets('the button stays off until the box is ticked, the address typed and the password given', (tester) async {
    const profile = KmProfile(userId: accountUserId, email: accountEmail);
    final routes = AccountRoutes();
    await openAccountWidget(tester, routes, () => const KemlockDeleteSheet(profile: profile));
    final confirm = t('kemlock.acct.delete.confirm');
    expect(button(tester, confirm).onPressed, isNull);

    await _tick(tester);
    await tester.enterText(field(t('kemlock.acct.delete.typed', {'email': accountEmail})), 'wrong@example.com');
    await tester.enterText(field(t('kemlock.acct.password.current')), 'the password');
    await tester.pump();
    expect(button(tester, confirm).onPressed, isNull, reason: 'the address does not match');

    await tester.enterText(field(t('kemlock.acct.delete.typed', {'email': accountEmail})), accountEmail);
    await tester.pump();
    expect(button(tester, confirm).onPressed, isNotNull);
    expect(routes.calls, isEmpty, reason: 'nothing is sent before the person confirms');
  });

  testWidgets('an account with a second step also needs its code', (tester) async {
    const profile = KmProfile(userId: accountUserId, email: accountEmail, twoStep: true, mail: true);
    await openAccountWidget(tester, AccountRoutes(), () => const KemlockDeleteSheet(profile: profile));

    await _tick(tester);
    await tester.enterText(field(t('kemlock.acct.delete.typed', {'email': accountEmail})), accountEmail);
    await tester.enterText(field(t('kemlock.acct.password.current')), 'the password');
    await tester.pump();
    expect(button(tester, t('kemlock.acct.delete.confirm')).onPressed, isNull);

    await tester.enterText(field(t('kemlock.acct.proof.field')), '123456');
    await tester.pump();
    expect(button(tester, t('kemlock.acct.delete.confirm')).onPressed, isNotNull);
  });

  testWidgets('an account with no master password says the server cannot check one', (tester) async {
    const profile = KmProfile(userId: accountUserId, email: accountEmail, hasPassword: false, sso: true);
    await openAccountWidget(tester, AccountRoutes(), () => const KemlockDeleteSheet(profile: profile));

    expect(find.text(t('kemlock.acct.delete.noPassword')), findsOneWidget);
    expect(button(tester, t('kemlock.acct.delete.confirm')).onPressed, isNull);
  });
}
