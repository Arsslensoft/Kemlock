import 'package:flutter_test/flutter_test.dart';

import '../features/breaches/breach_kit.dart';

// The domains of the breaches that took passwords, handed to the phone for the warning before a fill
void main() {
  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
  }

  testWidgets('hands the phone the domains of breaches that took passwords, while the vault is filled', (tester) async {
    final app = await openVaultWith(tester, prefs: {'autofill': true});
    await settle(tester);

    expect(app.autofill.breachedSites, containsAll(['canva.com', 'adobe.com']));
    // Trello's and Duolingo's breaches took no passwords
    expect(app.autofill.breachedSites, isNot(contains('trello.com')));
    expect(app.autofill.breachedSites, isNot(contains('duolingo.com')));
    expect(app.autofill.breachedSites, orderedEquals([...app.autofill.breachedSites]..sort()));
  });

  testWidgets('hands over nothing while the phone fills nothing of the vault', (tester) async {
    final app = await openVaultWith(tester);
    await settle(tester);

    expect(app.autofill.breachedSites, isEmpty);
  });

  testWidgets('hands it over once cards are the only thing filled', (tester) async {
    final app = await openVaultWith(tester, prefs: {'autofillCards': true});
    await settle(tester);

    expect(app.autofill.breachedSites, contains('adobe.com'));
  });
}
