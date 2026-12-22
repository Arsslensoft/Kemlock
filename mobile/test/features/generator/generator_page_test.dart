import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kemlock/features/generator/generator_body.dart';
import 'package:kemlock/features/generator/generator_page.dart';
import 'package:kemlock/features/generator/username_state.dart';
import 'package:kemlock/features/generator/word_list.dart';
import 'package:kemlock/features/logins/login_edit_sheet.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/models/generated_password.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:material_ui/material_ui.dart';

import '../../flows/flow_kit.dart';
import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import '../accounts/codes_fakes.dart';

void main() {
  /// The unlocked app on its Generator tab; the requests an alias service would get are added to [requests].
  Future<TestApp> openPage(WidgetTester tester, {List<http.Request>? requests}) async {
    final client = MockClient((request) async {
      requests?.add(request);
      return http.Response('{}', 500);
    });
    final app = TestApp();
    final overrides = <Override>[
      wordListProvider.overrideWith((ref) => const ['alpha', 'bravo']),
      forwarderClientProvider.overrideWithValue(client),
    ];
    await startApp(tester, app, overrides: overrides);
    await createVault(tester);
    await tester.pump(const Duration(seconds: 10));
    await tapOn(tester, tab('nav.generator'));
    return app;
  }

  Finder inPage(Finder finder) => find.descendant(of: find.byType(GeneratorPage), matching: finder);
  Finder inEdit(Finder finder) => find.descendant(of: find.byType(LoginEditSheet), matching: finder);
  Finder save() => find.byKey(const ValueKey('generator-save'));

  // The password has a key of its own; the username is the page's live region
  String shown(WidgetTester tester) => tester
      .widgetList<Semantics>(inPage(find.byType(Semantics)))
      .where((s) => s.key == const ValueKey('generator-value') || s.properties.liveRegion == true)
      .map((s) => s.properties.label)
      .whereType<String>()
      .first;

  testWidgets('"Save as login" opens a new login with the password in place, shown, and remembers it', (tester) async {
    final app = await openPage(tester);
    final password = shown(tester);
    expect(password, hasLength(20));
    expect(inPage(find.text(t('generator.characters', {'count': 20}))), findsOneWidget);
    expect(app.container.read(vaultControllerProvider).generated, isEmpty);

    await tapOn(tester, save());
    final input = tester.widget<TextField>(inEdit(field(t('logins.field.password'))));
    expect(input.controller!.text, password);
    expect(input.obscureText, isFalse);
    expect(app.container.read(vaultControllerProvider).generated.single.password, password);

    await tester.enterText(inEdit(field(t('logins.field.name'))), 'Larkspur Mail');
    await tester.pump();
    await tapOn(tester, inEdit(find.widgetWithText(FilledButton, t('logins.save'))));
    expect(app.container.read(vaultControllerProvider).logins.single.password, password);
    // The password is that login's now: the page has made another
    expect(shown(tester), isNot(password));
  });

  testWidgets('"Save as login" left without saving keeps the password on show', (tester) async {
    await openPage(tester);
    final password = shown(tester);

    await tapOn(tester, save());
    Navigator.of(tester.element(find.byType(LoginEditSheet))).pop();
    await tester.pumpAndSettle();

    expect(shown(tester), password);
  });

  testWidgets('"Again" makes another password', (tester) async {
    await openPage(tester);
    final password = shown(tester);

    await tapOn(tester, inPage(find.text(t('generator.again'))));
    expect(shown(tester), isNot(password));
  });

  testWidgets('"Save as login" on the Username tab opens a new login with the username in place', (tester) async {
    final app = await openPage(tester);
    await tapOn(tester, inPage(find.text(t('generator.mode.username'))));
    final username = shown(tester);
    expect(username, anyOf('alpha', 'bravo'));

    await tapOn(tester, save());
    expect(tester.widget<TextField>(inEdit(field(t('logins.field.username')))).controller!.text, username);
    expect(tester.widget<TextField>(inEdit(field(t('logins.field.password')))).controller!.text, isEmpty);
    expect(app.container.read(vaultControllerProvider).generated.single.password, username);
  });

  testWidgets('asks no alias service when it is opened or its tabs are switched', (tester) async {
    final requests = <http.Request>[];
    await openPage(tester, requests: requests);
    await tapOn(tester, inPage(find.text(t('generator.mode.username'))));
    await tapOn(tester, inPage(find.text(t('generator.username.type.forwarded'))));
    await tester.enterText(inPage(find.widgetWithText(TextField, t('generator.username.token'))), 'sl-key-123');
    await tester.pumpAndSettle();

    // Leaving, coming back with the alias kind kept, and switching the tabs
    await tapOn(tester, tab('nav.vault'));
    await tapOn(tester, tab('nav.generator'));
    await tapOn(tester, inPage(find.text(t('generator.mode.username'))));
    await tapOn(tester, inPage(find.text(t('generator.mode.password'))));
    await tapOn(tester, inPage(find.text(t('generator.mode.username'))));

    expect(inPage(find.text(t('generator.username.placeholder'))), findsOneWidget);
    expect(tester.widget<FilledButton>(save()).onPressed, isNull);
    expect(requests, isEmpty);
  });

  testWidgets('a recent password’s row fits a narrow phone with large text, in French', (tester) async {
    tester.view.physicalSize = const Size(320, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final state = openVault().copyWith(
      generated: const [GeneratedPassword(password: 'Xk9-news-generated', site: 'news.example', at: 0)],
    );

    await pumpScreen(
      tester,
      Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: GeneratorBody(page: true, onUse: (_, _) async => false),
        ),
      ),
      locale: AppLocale.fr,
      overrides: [
        fakeVault(FakeVaultController(state)),
        wordListProvider.overrideWith((ref) => const ['alpha', 'bravo']),
      ],
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final save = find.byTooltip(testCatalog.of(AppLocale.fr).t('generator.recent.save'));
    expect(tester.getRect(save).right, lessThanOrEqualTo(320));
  });
}
