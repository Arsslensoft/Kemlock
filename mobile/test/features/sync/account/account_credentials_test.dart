// The password and address sheets: what they check on the phone before anything is sent, and the address change's steps.
import 'package:flutter/material.dart' show Builder, SizedBox, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/account/account_credentials.dart';
import 'package:kemlock/features/sync/account/account_support.dart';
import 'package:kemlock/features/sync/kemlock/km_account_changes.dart';

import '../../../helpers/test_app.dart';
import '../sync_screen_kit.dart';
import 'account_kit.dart';

const _profile = KmProfile(userId: accountUserId, email: accountEmail);

void main() {
  setUpAll(makeAccountOwner);

  test('a new password needs 12 characters, twice the same, and a change', () {
    expect(passwordProblem('old password here', 'short', 'short'), 'short');
    expect(passwordProblem('old password here', 'a long enough one', 'a long enough ONE'), 'mismatch');
    expect(passwordProblem('a long enough one', 'a long enough one', 'a long enough one'), 'same');
    expect(passwordProblem('old password here', 'a long enough one', 'a long enough one'), isNull);
  });

  test('an email is something@something.tld', () {
    expect(looksLikeEmail(' me@example.com '), isTrue);
    expect(looksLikeEmail('me@example'), isFalse);
    expect(looksLikeEmail('me example@x.io'), isFalse);
  });

  test('the token is read out of the link of the mail, or taken as it is', () {
    expect(emailTokenOf(' https://kem.example.com/confirm-email?token=abc123&x=1 '), 'abc123');
    expect(emailTokenOf('abc123'), 'abc123');
  });

  testWidgets('the change button waits for a valid new password and says what is wrong', (tester) async {
    await openAccountWidget(tester, AccountRoutes(), () => const KemlockPasswordSheet(profile: _profile));
    final change = t('kemlock.acct.password.change');
    expect(button(tester, change).onPressed, isNull);

    await tester.enterText(field(t('kemlock.acct.password.current')), 'the old password');
    await tester.enterText(field(t('kemlock.acct.password.next')), 'short');
    await tester.enterText(field(t('kemlock.acct.password.again')), 'short');
    await tester.pump();
    expect(find.text(t('kemlock.acct.password.problem.short', {'min': 12})), findsOneWidget);
    expect(button(tester, change).onPressed, isNull);

    await tester.enterText(field(t('kemlock.acct.password.next')), 'a much longer new password');
    await tester.enterText(field(t('kemlock.acct.password.again')), 'a much longer new passwordX');
    await tester.pump();
    expect(find.text(t('kemlock.acct.password.problem.mismatch')), findsOneWidget);

    await tester.enterText(field(t('kemlock.acct.password.again')), 'a much longer new password');
    await tester.pump();
    expect(button(tester, change).onPressed, isNotNull);
  });

  testWidgets('an account with a second step also asks for a code before it changes anything', (tester) async {
    await openAccountWidget(
      tester,
      AccountRoutes(),
      () => const KemlockPasswordSheet(profile: KmProfile(userId: accountUserId, email: accountEmail, twoStep: true, mail: true)),
    );
    await tester.enterText(field(t('kemlock.acct.password.current')), 'the old password');
    await tester.enterText(field(t('kemlock.acct.password.next')), 'a much longer new password');
    await tester.enterText(field(t('kemlock.acct.password.again')), 'a much longer new password');
    await tester.pump();
    expect(button(tester, t('kemlock.acct.password.change')).onPressed, isNull);

    await tester.enterText(field(t('kemlock.acct.proof.field')), '123456');
    await tester.pump();
    expect(button(tester, t('kemlock.acct.password.change')).onPressed, isNotNull);
  });

  testWidgets('a pending address change can be cancelled', (tester) async {
    final routes = AccountRoutes()..on('DELETE /account/email', <String, Object?>{});
    await openAccountWidget(
      tester,
      routes,
      () => const KemlockEmailSheet(profile: KmProfile(userId: accountUserId, email: accountEmail, pendingEmail: 'new@example.com')),
    );
    expect(find.text(t('kemlock.acct.email.pending', {'email': 'new@example.com'})), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('account-email-cancel')));
    await tester.pumpAndSettle();

    expect(routes.count('DELETE /account/email'), 1);
    expect(find.text(t('kemlock.acct.email.pending', {'email': 'new@example.com'})), findsNothing);
  });

  testWidgets('the link of the mail confirms the new address without a session', (tester) async {
    final routes = AccountRoutes()..on('POST /account/email/confirm', {'email': 'new@example.com'});
    await openAccountWidget(
      tester,
      routes,
      () => const KemlockEmailSheet(profile: KmProfile(userId: accountUserId, email: accountEmail, pendingEmail: 'new@example.com')),
    );

    await tester.enterText(field(t('kemlock.acct.email.token')), 'https://kem.example.com/confirm?token=tok-1');
    await tester.pump();
    await tapButton(tester, t('kemlock.acct.email.confirm'));

    expect(routes.bodies['POST /account/email/confirm'], {'token': 'tok-1'});
    expect(find.text(t('kemlock.acct.email.confirmed', {'email': 'new@example.com'})), findsOneWidget);
  });

  testWidgets('every account issue has its words, and a downgraded server is told apart from an unsupported one', (tester) async {
    final words = <KmAccountIssue, String>{};
    await pumpScreen(
      tester,
      Builder(
        builder: (context) {
          for (final issue in KmAccountIssue.values) {
            words[issue] = accountProblemText(context, KmAccountError(issue));
          }
          return const SizedBox();
        },
      ),
    );

    for (final issue in KmAccountIssue.values) {
      expect(words[issue], t('kemlock.acct.problem.${issue.name}'), reason: '${issue.name} has a message in the catalog');
    }
    expect(words[KmAccountIssue.downgrade], isNot(words[KmAccountIssue.unsupported]));
    expect(words[KmAccountIssue.unsupported], isNot(contains('web vault')));
  });
}
