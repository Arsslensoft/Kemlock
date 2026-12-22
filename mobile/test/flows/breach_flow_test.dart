import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/breaches/breach_widgets.dart';
import 'package:kemlock/ui/ui.dart';

import '../features/breaches/breach_kit.dart';
import '../helpers/test_app.dart';
import 'flow_kit.dart';

/// Breach alerts from end to end, through the screens, on the list made from Have I Been
/// Pwned's own answer: a vault whose Trello account was added before Trello's breach was
/// listed.
void main() {
  testWidgets('a new breach is found from Settings on the Security hub, dealt with, and comes back with Undo', (tester) async {
    final app = await openVaultWith(tester, accounts: [breachAccount('a1', 'Trello'), breachAccount('a2', 'GitHub')]);

    // Settings: the Security row opens the hub, which names the breach and the account
    await tapOn(tester, find.widgetWithText(GroupRow, t('security.title')));
    expect(find.text(t('security.report.services')), findsOneWidget);
    expect(find.text('Jan 16, 2024 · 15,111,945 accounts · trello.com'), findsOneWidget);
    expect(find.text('Trello · a1@example.com'), findsOneWidget);
    expect(find.text(t('security.credit.hibp')), findsOneWidget);

    // Dealt with: the report has nothing left
    await tapOn(tester, find.text(t('breaches.dealtWith')));
    expect(find.text(t('security.report.services')), findsNothing);
    expect(app.state.accounts.first.breachesDismissed, ['Trello']);

    // Undo, from the toast: the breach is new again
    await tapOn(tester, find.text(t('app.undo')));
    expect(find.text(t('security.report.services')), findsOneWidget);
    expect(app.state.accounts.first.breachesDismissed, isNull);
  });

  testWidgets('an account\'s sheet warns of the breach, and lists it as an earlier one once dealt with', (tester) async {
    final app = await openVaultWith(
      tester,
      route: '/accounts',
      accounts: [breachAccount('a1', 'Trello', label: 'me')],
    );

    await tapOn(tester, accountRow('Trello'));
    expect(find.descendant(of: accountSheet, matching: find.text(t('breaches.alert.title', {'name': 'Trello'}))), findsOneWidget);
    expect(find.descendant(of: accountSheet, matching: find.byType(BreachCredit)), findsOneWidget);

    await tapOn(tester, find.descendant(of: accountSheet, matching: find.text(t('breaches.dealtWith'))));

    expect(find.text(t('breaches.alert.title', {'name': 'Trello'})), findsNothing);
    expect(find.descendant(of: accountSheet, matching: find.text(t('breaches.earlier'))), findsOneWidget);
    expect(find.descendant(of: accountSheet, matching: find.text('Trello, 2024')), findsOneWidget);
    expect(app.state.accounts.single.breachesDismissed, ['Trello']);

    // The vault stays dealt with after the app starts again
    final again = await app.restart(tester);
    await again.unlock(tester, 'pw');
    expect(again.state.accounts.single.breachesDismissed, ['Trello']);
  });
}
