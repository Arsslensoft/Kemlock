import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderContainer;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/features/generator/forwarders/forwarder.dart';
import 'package:kemlock/features/generator/generator.dart';
import 'package:kemlock/features/generator/generator_sheet.dart';
import 'package:kemlock/features/generator/username_generator.dart';
import 'package:kemlock/features/generator/username_service.dart';
import 'package:kemlock/features/generator/username_state.dart';
import 'package:kemlock/features/generator/word_list.dart';
import 'package:kemlock/platform/secret_selection.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:kemlock/vault/vault_registry.dart' show keyOffline;
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_app.dart';

/// A source of zeros, so the first word of the list and the first character of the alphabet are drawn every time.
class _Zeros implements ByteSource {
  @override
  int nextByte() => 0;
}

void main() {
  /// Opens the generator on its username tab; the requests the fake service gets are in [requests], and what it gave back in [results].
  Future<({List<http.Request> requests, List<String?> results, ProviderContainer container})> open(
    WidgetTester tester, {
    http.Response Function(http.Request request)? answer,
    KeyValueStore? store,
    String? website,
  }) async {
    final requests = <http.Request>[];
    final results = <String?>[];
    final client = MockClient((request) async {
      requests.add(request);
      return (answer ?? (_) => http.Response('{}', 500))(request);
    });
    final container = await pumpScreen(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () async => results.add(await showGeneratorSheet(context, mode: GeneratorMode.username, website: website)),
            child: const Text('open'),
          ),
        ),
      ),
      store: store,
      overrides: [
        wordListProvider.overrideWith((ref) => const ['alpha', 'bravo']),
        forwarderClientProvider.overrideWithValue(client),
        usernameServiceProvider.overrideWith((ref) => UsernameService(source: _Zeros(), client: ref.watch(forwarderClientProvider))),
      ],
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return (requests: requests, results: results, container: container);
  }

  String shown(WidgetTester tester) => tester
      .widgetList<Semantics>(find.descendant(of: find.byType(GeneratorSheet), matching: find.byType(Semantics)))
      .where((s) => s.properties.liveRegion == true)
      .map((s) => s.properties.label)
      .whereType<String>()
      .first;

  Future<void> tapVisible(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('opens on the username tab and makes a word at once, which "Use this username" gives back', (tester) async {
    final opened = await open(tester);
    expect(find.text(t('generator.username.title')), findsWidgets);
    expect(shown(tester), 'alpha');

    await tapVisible(tester, find.text(t('generator.username.use')));
    expect(opened.results, ['alpha']);
  });

  testWidgets('makes a plus address from the base address', (tester) async {
    await open(tester);
    await tester.tap(find.text(t('generator.username.type.plus')));
    await tester.pumpAndSettle();
    // Nothing to make it from yet
    expect(find.text(t('generator.username.error.noBaseAddress')), findsOneWidget);
    expect(tester.widget<AppAlert>(find.byType(AppAlert)).severity, AlertSeverity.info);

    await tester.enterText(find.widgetWithText(TextField, t('generator.username.baseEmail')), 'ada@example.org');
    await tester.pumpAndSettle();
    expect(shown(tester), 'ada+aaaaaaaa@example.org');
    expect(find.text(t('generator.username.error.noBaseAddress')), findsNothing);

    await tester.enterText(find.widgetWithText(TextField, t('generator.username.baseEmail')), 'not an address');
    await tester.pumpAndSettle();
    expect(find.text(t('generator.username.error.badBaseAddress')), findsOneWidget);
  });

  testWidgets('makes a catch-all address at the domain', (tester) async {
    await open(tester);
    await tester.tap(find.text(t('generator.username.type.catchall')));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, t('generator.username.catchAll')), 'catch.example.org');
    await tester.pumpAndSettle();
    expect(shown(tester), 'aaaaaaaa@catch.example.org');
  });

  testWidgets('keeps the base address and the catch-all domain apart when the kind is switched', (tester) async {
    await open(tester);
    await tester.tap(find.text(t('generator.username.type.plus')));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, t('generator.username.baseEmail')), 'ada@example.org');
    await tester.pumpAndSettle();

    await tester.tap(find.text(t('generator.username.type.catchall')));
    await tester.pumpAndSettle();
    // The catch-all field starts empty, not with the address typed in the other one
    expect(find.widgetWithText(TextField, 'ada@example.org'), findsNothing);
    await tester.enterText(find.widgetWithText(TextField, t('generator.username.catchAll')), 'catch.example.org');
    await tester.pumpAndSettle();

    await tester.tap(find.text(t('generator.username.type.plus')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'ada@example.org'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'catch.example.org'), findsNothing);
  });

  testWidgets('creates an alias at the chosen service for the website, only when asked, and keeps the choices', (tester) async {
    final opened = await open(
      tester,
      website: 'https://www.shop.example.com/login',
      answer: (request) => http.Response(jsonEncode({'email': 'word_x@simplelogin.com'}), 201),
    );
    await tester.tap(find.text(t('generator.username.type.forwarded')));
    await tester.pumpAndSettle();
    // Choosing the kind makes no alias
    expect(opened.requests, isEmpty);
    expect(find.text(t('generator.username.placeholder')), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, t('generator.username.token')), 'sl-key-123');
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text(t('generator.username.create')));

    final request = opened.requests.single;
    expect(request.url.toString(), 'https://app.simplelogin.io/api/alias/random/new?hostname=shop.example.com');
    expect(request.headers['Authentication'], 'sl-key-123');
    expect(shown(tester), 'word_x@simplelogin.com');

    // The token is in the settings, which the vault keeps encrypted
    final settings = opened.container.read(usernameSettingsProvider).value!;
    expect(settings.type, UsernameType.forwarded);
    expect(settings.forwarder, ForwarderId.simpleLogin);
    expect(settings.forwarderSettings(ForwarderId.simpleLogin).token, 'sl-key-123');

    await tapVisible(tester, find.text(t('generator.username.use')));
    expect(opened.results, ['word_x@simplelogin.com']);
  });

  testWidgets('says in words why an alias could not be made', (tester) async {
    await open(tester, answer: (request) => http.Response(jsonEncode({'error': 'Wrong api key'}), 401));
    await tester.tap(find.text(t('generator.username.type.forwarded')));
    await tester.pumpAndSettle();

    // No key yet: nothing is asked
    await tapVisible(tester, find.text(t('generator.username.create')));
    expect(find.text(t('generator.username.error.notConfigured')), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, t('generator.username.token')), 'bad-key');
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text(t('generator.username.create')));
    expect(find.textContaining(t('generator.username.error.invalidToken')), findsOneWidget);
    expect(find.textContaining('Wrong api key'), findsOneWidget);
    // The key is in its field, and nowhere else on the screen: no message echoes it
    expect(
      find.byWidgetPredicate((widget) => widget is Text && (widget.data ?? widget.textSpan?.toPlainText() ?? '').contains('bad-key')),
      findsNothing,
    );
  });

  testWidgets('asks for a domain from addy.io and a base URL from the services that can be self-hosted', (tester) async {
    await open(tester);
    await tester.tap(find.text(t('generator.username.type.forwarded')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, t('generator.username.baseUrl')), findsOneWidget);
    expect(find.widgetWithText(TextField, t('generator.username.domain')), findsNothing);

    await tester.tap(find.byType(DropdownButtonFormField<ForwarderId>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('addy.io').last);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, t('generator.username.domain')), findsOneWidget);

    await tester.tap(find.byType(DropdownButtonFormField<ForwarderId>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Firefox Relay').last);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, t('generator.username.baseUrl')), findsNothing);
    expect(find.widgetWithText(TextField, t('generator.username.domain')), findsNothing);
  });

  testWidgets('makes no alias while offline mode is on', (tester) async {
    final store = KeyValueStore.memory();
    final opened = await open(tester, store: store, answer: (request) => http.Response(jsonEncode({'email': 'a@b.co'}), 201));
    store.setItem(keyOffline, jsonEncode({'on': true}));
    await tester.tap(find.text(t('generator.username.type.forwarded')));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, t('generator.username.token')), 'key');
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text(t('generator.username.create')));

    expect(find.text(t('generator.username.error.offline')), findsOneWidget);
    expect(opened.requests, isEmpty);
  });

  testWidgets('has a Password tab that goes back to the password generator', (tester) async {
    await open(tester);
    await tester.tap(find.text(t('generator.mode.password')));
    await tester.pumpAndSettle();
    expect(find.text(t('generator.use')), findsOneWidget);
  });

  testWidgets('alias API key field routes selection through the secret clipboard', (tester) async {
    await open(tester);
    await tester.tap(find.text(t('generator.username.type.forwarded')));
    await tester.pumpAndSettle();

    final token = find.widgetWithText(TextField, t('generator.username.token'));
    expect(find.ancestor(of: token, matching: find.byType(SecretSelection)), findsOneWidget);
    expect(tester.widget<TextField>(token).contextMenuBuilder, secretTextMenu);

    final baseUrl = find.widgetWithText(TextField, t('generator.username.baseUrl'));
    expect(find.ancestor(of: baseUrl, matching: find.byType(SecretSelection)), findsNothing);
  });

  testWidgets('shows no strength bar for a username, which is no secret', (tester) async {
    await open(tester);
    expect(shown(tester), 'alpha');
    expect(find.descendant(of: find.byType(GeneratorSheet), matching: find.byType(ProgressBar)), findsNothing);
  });
}
