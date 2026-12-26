import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/build_kind.dart';
import 'package:kemlock/core/project_links.dart';
import 'package:kemlock/features/settings/about_page.dart';
import 'package:kemlock/features/settings/app_version.dart';
import 'package:kemlock/features/settings/native_licenses.dart';
import 'package:kemlock/features/settings/settings_page.dart';
import 'package:kemlock/features/settings/terms_page.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/router.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import '../backup/backup_test_kit.dart' show FakeLinks;

/// The whole app, unlocked, on a screen tall enough for all of [location].
Future<TestApp> _open(WidgetTester tester, String location, {List<Override> overrides = const []}) async {
  tester.view.physicalSize = const Size(800, 8000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final app = TestApp();
  await tester.runAsync(() => app.createVault('pw'));
  await app.pump(tester, overrides: [appVersionProvider.overrideWith((ref) async => '1.1.0'), ...overrides]);
  await app.unlock(tester, 'pw');
  app.container.read(routerProvider).go(location);
  await tester.pumpAndSettle();
  return app;
}

void main() {
  group('About', () {
    testWidgets('shows the app, its version, its features and its promise', (tester) async {
      await _open(tester, '/about');

      expect(find.text(t('app.settings.section.about')), findsOneWidget);
      expect(find.text(t('app.title')), findsOneWidget);
      expect(find.text(t('app.about.tagline')), findsOneWidget);
      // The vault holds more than codes
      expect(t('app.about.tagline'), startsWith('Your vault.'));
      expect(find.text(t('settings.version', {'version': '1.1.0'})), findsOneWidget);
      expect(find.text(t('app.about.developer', {'name': developerName})), findsOneWidget);
      expect(find.text(t('app.about.description')), findsOneWidget);
      expect(find.text(t('app.about.features.title').toUpperCase()), findsOneWidget);
      expect(find.text(t('about.section.promise').toUpperCase()), findsOneWidget);
      for (final id in [
        'app.about.feature.offline',
        'app.about.feature.encrypted',
        'app.about.feature.biometric',
        'app.about.feature.qr',
        'app.about.privacy.title',
        'app.about.storage.title',
        'app.about.postquantum.title',
      ]) {
        expect(find.text(t(id)), findsOneWidget, reason: id);
      }
    });

    testWidgets('keeps the algorithm names in Technical details, closed at first', (tester) async {
      await _open(tester, '/about');
      final algorithms = find.textContaining(RegExp('ML-KEM|ML-DSA|AES|scrypt|Argon2|PBKDF2|OPAQUE|DPoP'));

      expect(find.text(t('about.tech.title')), findsOneWidget);
      expect(algorithms, findsNothing);

      await tester.ensureVisible(find.text(t('about.tech.title')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t('about.tech.title')));
      await tester.pumpAndSettle();

      for (final part in ['vault', 'password', 'server', 'signin', 'device', 'transfer']) {
        expect(find.text(t('about.tech.$part.title')), findsOneWidget, reason: part);
        expect(find.text(t('about.tech.$part.body')), findsOneWidget, reason: part);
      }

      await tester.tap(find.text(t('about.tech.title')));
      await tester.pumpAndSettle();
      expect(algorithms, findsNothing);
    });

    // openspec: add-passwords, task 3.5
    testWidgets('credits the word list and the Public Suffix List', (tester) async {
      await _open(tester, '/about');
      await tester.scrollUntilVisible(find.text(t('about.credits')), 200, scrollable: find.byType(Scrollable).first);

      expect(find.text(t('about.section.credits').toUpperCase()), findsOneWidget);
      expect(find.textContaining('CC BY 3.0 US'), findsOneWidget);
      expect(find.textContaining('MPL 2.0'), findsOneWidget);
    });

    testWidgets('opens the licences of what the app is built from', (tester) async {
      await _open(tester, '/about');
      await tester.ensureVisible(find.text(t('about.licences')));
      await tester.pumpAndSettle();

      await tester.tap(find.text(t('about.licences')));
      // The page spins while it reads the notices, which a test's clock never ends
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.byType(LicensePage), findsOneWidget);
    });

    test('lists the native libraries, and ML Kit only in the Android store build', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      Future<List<String>> packages(TargetPlatform platform, BuildKind build) async => [
        await for (final entry in nativeLicences(platform, build)) ...entry.packages,
      ];

      expect(await packages(TargetPlatform.android, BuildKind.store), containsAll(['AndroidX', 'Tink', 'Google ML Kit', 'PDFium']));
      final free = await packages(TargetPlatform.android, BuildKind.free);
      expect(free, contains('AndroidX'));
      expect(free, isNot(anyOf(contains('Google ML Kit'), contains('PDFium'))));
      expect(await packages(TargetPlatform.iOS, BuildKind.store), isNot(anyOf(contains('Google ML Kit'), contains('AndroidX'))));
    });

    // openspec: add-fdroid-release, "The app says which build it is"
    testWidgets('says which build it is, and hands the browser the page on checking it', (tester) async {
      final links = FakeLinks();
      await _open(tester, '/about', overrides: [links.asOverride]);

      final free = buildKind == BuildKind.free;
      expect(find.text(t(free ? 'about.build.free' : 'about.build.store')), findsOneWidget);
      expect(find.text(t(free ? 'about.build.store' : 'about.build.free')), findsNothing);
      expect(links.opened, isEmpty);

      await tester.ensureVisible(find.text(t('about.build.check')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t('about.build.check')));
      await tester.pumpAndSettle();

      expect(links.opened, [reproducibleBuildsPage]);
      expect(reproducibleBuildsPage.path, endsWith('/docs/reproducible-builds.md'));
    });

    testWidgets('goes back to Settings', (tester) async {
      await _open(tester, '/about');

      await tester.tap(find.bySemanticsLabel(t('nav.back')));
      await tester.pumpAndSettle();

      expect(find.byType(SettingsPage), findsOneWidget);
    });

    testWidgets('goes back to Settings with the phone back gesture', (tester) async {
      await _open(tester, '/about');

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.byType(SettingsPage), findsOneWidget);
    });

    testWidgets('leads to the terms', (tester) async {
      await _open(tester, '/about');

      await tester.tap(find.text(t('app.terms.title')));
      await tester.pumpAndSettle();

      expect(find.byType(TermsPage), findsOneWidget);
    });
  });

  testWidgets('the addresses they had beside Settings lead to them', (tester) async {
    await _open(tester, '/about');
    expect(find.byType(AboutPage), findsOneWidget);
    await _open(tester, '/terms');
    expect(find.byType(TermsPage), findsOneWidget);
  });

  testWidgets('on an iPhone a swipe from the left edge goes back to Settings', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await _open(tester, '/settings/about');
      expect(find.byType(AboutPage), findsOneWidget);

      await tester.dragFrom(const Offset(5, 600), const Offset(700, 0));
      await tester.pumpAndSettle();

      expect(find.byType(AboutPage), findsNothing);
      expect(find.byType(SettingsPage), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  group('Terms', () {
    testWidgets('shows every section of the terms and the privacy policy', (tester) async {
      await _open(tester, '/terms');

      expect(find.text(t('app.terms.title')), findsOneWidget);
      expect(find.text(t('app.terms.lastUpdated', {'date': 'December 22, 2026'})), findsOneWidget);
      expect(find.text(t('app.terms.intro')), findsOneWidget);
      expect(find.text(t('app.terms.section.terms').toUpperCase()), findsOneWidget);
      expect(find.text(t('app.terms.section.privacy').toUpperCase()), findsOneWidget);
      expect(find.text(t('app.privacy.intro')), findsOneWidget);
      for (var i = 1; i <= 7; i++) {
        expect(find.text(t('app.terms.s$i.title')), findsOneWidget);
        expect(find.text(t('app.terms.s$i.body')), findsOneWidget);
      }
      for (var i = 1; i <= 5; i++) {
        expect(find.text(t('app.privacy.s$i.title')), findsOneWidget);
        expect(find.text(t('app.privacy.s$i.body')), findsOneWidget);
      }
      expect(find.text(t('app.terms.contact', {'name': developerName})), findsOneWidget);
    });

    test('the privacy policy says what each report check sends, in both languages', () {
      final english = t('app.privacy.s2.body');
      expect(english, contains('each password in your vault'));
      expect(english, contains('2FA Directory'));
      expect(english, contains('email address'));
      expect(english, contains('Klavidor Server'));

      final french = testCatalog.of(AppLocale.fr).t('app.privacy.s2.body');
      expect(french, contains('chaque mot de passe de votre coffre'));
      expect(french, contains('2FA Directory'));
      expect(french, contains('adresse e-mail'));
      expect(french, contains('Klavidor Server'));
    });

    test('the policy names every way the app goes online, and owns up to the accounts and backups', () {
      final english = t('app.privacy.s2.body');
      for (final words in [
        'WebDAV',
        'email address',
        'Send link',
        'Push notifications',
        'email alias',
        'OpenPGP',
        'On Android, when another app asks',
        'backup',
        'Vaultwarden',
      ]) {
        expect(english, contains(words));
      }
      for (final id in ['app.privacy.s1.body', 'app.about.privacy.body']) {
        expect(t(id), isNot(contains('no accounts')), reason: id);
        expect(testCatalog.of(AppLocale.fr).t(id), isNot(contains('aucun compte.')), reason: id);
      }
    });

    testWidgets('dates the terms in the app language', (tester) async {
      final app = await _open(tester, '/terms');

      app.container.read(localeProvider.notifier).setLocale(AppLocale.fr);
      await tester.pumpAndSettle();

      expect(find.text(testCatalog.of(AppLocale.fr).t('app.terms.lastUpdated', {'date': '22 décembre 2026'})), findsOneWidget);
    });

    // openspec: add-fdroid-release, "The app says which build it is"
    testWidgets('says which build it is, and hands the browser the page on checking it', (tester) async {
      final links = FakeLinks();
      await _open(tester, '/about', overrides: [links.asOverride]);

      final free = buildKind == BuildKind.free;
      expect(find.text(t(free ? 'about.build.free' : 'about.build.store')), findsOneWidget);
      expect(find.text(t(free ? 'about.build.store' : 'about.build.free')), findsNothing);
      expect(links.opened, isEmpty);

      await tester.ensureVisible(find.text(t('about.build.check')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t('about.build.check')));
      await tester.pumpAndSettle();

      expect(links.opened, [reproducibleBuildsPage]);
      expect(reproducibleBuildsPage.path, endsWith('/docs/reproducible-builds.md'));
    });

    testWidgets('goes back to Settings', (tester) async {
      await _open(tester, '/terms');

      await tester.tap(find.bySemanticsLabel(t('nav.back')));
      await tester.pumpAndSettle();

      expect(find.byType(SettingsPage), findsOneWidget);
    });

    testWidgets('goes back to Settings with the phone back gesture', (tester) async {
      await _open(tester, '/terms');

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.byType(SettingsPage), findsOneWidget);
    });
  });

  // openspec: add-fdroid-release, "The free build has no store"; every build is free now
  testWidgets('About, Privacy and Terms name no store, no store service, no subscription and no Premium', (tester) async {
    String shown() => tester.widgetList<RichText>(find.byType(RichText)).map((text) => text.text.toPlainText()).join('\n');

    await _open(tester, '/about');
    final about = shown();
    final app = await _open(tester, '/terms');
    final terms = shown();
    expect(app.container.read(routerProvider).state.uri.path, '/settings/terms');

    for (final (page, text) in [('About', about), ('Terms and Privacy', terms)]) {
      for (final word in ['App Store', 'Google Play', 'StoreKit', 'subscription', 'Premium']) {
        expect(text.toLowerCase(), isNot(contains(word.toLowerCase())), reason: '$page says "$word"');
      }
    }
    expect(terms, contains(t('app.privacy.s3.title')));
  });
}
