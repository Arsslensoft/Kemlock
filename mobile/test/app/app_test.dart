import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/app/tab_bar.dart';
import 'package:kemlock/app/theme_choice.dart';
import 'package:kemlock/core/toasts.dart';
import 'package:kemlock/features/accounts/accounts_page.dart';
import 'package:kemlock/features/generator/generator_page.dart';
import 'package:kemlock/features/lock/lock_screen.dart';
import 'package:kemlock/features/lock/setup_screen.dart';
import 'package:kemlock/features/security/security_page.dart';
import 'package:kemlock/features/settings/prefs.dart';
import 'package:kemlock/features/settings/settings_page.dart';
import 'package:kemlock/features/vault/vault_page.dart';
import 'package:kemlock/platform/device_keys.dart';
import 'package:kemlock/platform/push.dart';
import 'package:kemlock/router.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:material_ui/material_ui.dart';

import '../fakes/fake_credential_exchange.dart';
import '../fakes/fake_device_keys.dart';
import '../fakes/fake_push_tokens.dart';
import '../fakes/fake_shared_items.dart';
import '../flows/flow_kit.dart' show createVault, location, useTallPhone;
import '../helpers/app_harness.dart';
import '../helpers/test_app.dart';

void main() {
  group('the vault gate', () {
    testWidgets('starts at setup on a phone without a vault', (tester) async {
      await TestApp().pump(tester);

      expect(find.byType(SetupScreen), findsOneWidget);
      expect(find.byType(AppTabBar), findsNothing);
    });

    testWidgets('deletes the biometric unlock keys an earlier install left in an iPhone’s Keychain', (tester) async {
      // UserDefaults went with the uninstall; the Keychain kept the key
      final app = TestApp();
      app.unlockKeys.keys[mainVault] = Uint8List(32);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        await app.pump(tester);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }

      expect(find.byType(SetupScreen), findsOneWidget);
      expect(app.unlockKeys.calls, ['deleteAll']);
      expect(app.unlockKeys.keys, isEmpty);
    });

    testWidgets('leaves the keys alone at a start with a vault, or on Android, whose keys go with the app', (tester) async {
      final app = TestApp();
      await tester.runAsync(() => app.createVault('pw'));
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        await app.pump(tester);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
      expect(find.byType(LockScreen), findsOneWidget);

      final android = TestApp();
      await android.pump(tester);
      expect(find.byType(SetupScreen), findsOneWidget);

      expect([...app.unlockKeys.calls, ...android.unlockKeys.calls], isEmpty);
    });

    testWidgets('starts at the lock screen when a vault is on the phone', (tester) async {
      final app = TestApp();
      await tester.runAsync(() => app.createVault('pw'));

      await app.pump(tester);

      expect(find.byType(LockScreen), findsOneWidget);
    });

    testWidgets('opens on the Vault tab and locks back to the lock screen', (tester) async {
      final app = TestApp();
      await tester.runAsync(() => app.createVault('pw'));
      await app.pump(tester);

      await app.unlock(tester, 'pw');
      expect(find.byType(VaultPage), findsOneWidget);
      expect(find.byType(AppTabBar), findsOneWidget);

      app.controller.lock();
      await tester.pumpAndSettle();
      expect(find.byType(LockScreen), findsOneWidget);
    });

    testWidgets('covers the page it locked on, and the sheet over it, from the lock screen’s first frame', (tester) async {
      final app = TestApp();
      await tester.runAsync(() => app.createVault('pw'));
      await app.pump(tester);
      await app.unlock(tester, 'pw');
      unawaited(
        showAppBottomSheet<void>(tester.element(find.byType(VaultPage)), label: 'Secret', builder: (_) => const Text('A shown secret')),
      );
      await tester.pumpAndSettle();
      expect(find.text('A shown secret'), findsOneWidget);

      app.controller.lock();
      await tester.pump();

      expect(find.byType(LockScreen), findsOneWidget);
      // Neither is painted under the lock screen while it comes in
      expect(find.byType(VaultPage), findsNothing);
      expect(find.text('A shown secret'), findsNothing);
    });

    testWidgets('comes back to the page the vault was locked on', (tester) async {
      final app = TestApp();
      await tester.runAsync(() => app.createVault('pw'));
      await app.pump(tester);
      await app.unlock(tester, 'pw');
      await tester.tap(find.text(t('nav.codes')));
      await tester.pumpAndSettle();

      app.controller.lock();
      await tester.pumpAndSettle();
      await app.unlock(tester, 'pw');

      expect(find.byType(AccountsPage), findsOneWidget);
    });

    testWidgets('does not come back to a page left with the system’s Back', (tester) async {
      final app = TestApp();
      await tester.runAsync(() => app.createVault('pw'));
      await app.pump(tester);
      await app.unlock(tester, 'pw');
      app.container.read(routerProvider).go('/vault/trash');
      await tester.pumpAndSettle();
      expect(location(app), '/vault/trash');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(location(app), '/vault');

      app.controller.lock();
      await tester.pumpAndSettle();
      await app.unlock(tester, 'pw');

      expect(location(app), '/vault');
    });

    testWidgets('does not open again, after an unlock, what a link had opened on the Codes page', (tester) async {
      final app = TestApp();
      await tester.runAsync(() => app.createVault('pw'));
      await app.pump(tester);
      await app.unlock(tester, 'pw');
      app.container.read(routerProvider).go('/accounts?open=go&at=1');
      await tester.pumpAndSettle();
      expect(tester.widget<AccountsPage>(find.byType(AccountsPage)).openBackup, 'go');

      app.controller.lock();
      await tester.pumpAndSettle();
      await app.unlock(tester, 'pw');

      expect(location(app), '/accounts');
      final page = tester.widget<AccountsPage>(find.byType(AccountsPage));
      expect((page.openBackup, page.recovery, page.request), (null, false, null));
    });

    testWidgets('goes to setup after the last vault is deleted', (tester) async {
      final app = TestApp();
      await tester.runAsync(() => app.createVault('pw'));
      await app.pump(tester);
      await app.unlock(tester, 'pw');

      app.controller.deleteVault();
      await tester.pumpAndSettle();

      expect(find.byType(SetupScreen), findsOneWidget);
    });

    testWidgets('opens a vault made after a reset on the Vault tab, not where the old one was', (tester) async {
      useTallPhone(tester);
      final app = TestApp();
      await tester.runAsync(() => app.createVault('pw'));
      // The deletion waits for these to answer, and in fake time their channels never do
      await app.pump(
        tester,
        overrides: [
          pushTokensProvider.overrideWithValue(FakePushTokens.apns()),
          FakeCredentialExport().asOverride,
          deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
          ...nothingShared(),
        ],
      );
      await app.unlock(tester, 'pw');
      await tester.tap(find.text(t('nav.codes')));
      await tester.pumpAndSettle();
      app.controller.deleteVault();
      await tester.pumpAndSettle();

      await createVault(tester);

      expect(find.byType(VaultPage), findsOneWidget);
      expect(location(app), '/vault');
    });
  });

  group('the tabs', () {
    testWidgets('switch between Vault, Codes, Generator and Settings', (tester) async {
      final app = TestApp();
      await tester.runAsync(() => app.createVault('pw'));
      await app.pump(tester);
      await app.unlock(tester, 'pw');

      for (final (id, page) in [
        ('nav.settings', SettingsPage),
        ('nav.codes', AccountsPage),
        ('nav.generator', GeneratorPage),
        ('nav.vault', VaultPage),
      ]) {
        await tester.tap(find.descendant(of: find.byType(AppTabBar), matching: find.text(t(id))));
        await tester.pumpAndSettle();
        expect(find.byType(page), findsOneWidget, reason: id);
        final tab = find.descendant(of: find.byType(AppTabBar), matching: find.bySemanticsLabel(t(id)));
        expect(tester.getSemantics(tab), isSemantics(isSelected: true), reason: id);
      }
    });

    testWidgets('do not paint the leaving page under the entering page during transitions', (tester) async {
      final app = TestApp();
      await tester.runAsync(() => app.createVault('pw'));
      await app.pump(tester);
      await app.unlock(tester, 'pw');
      // Run with animations enabled, as on a real phone
      tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
      await tester.pump();

      // Shell-to-shell tab transition
      await tester.tap(find.text(t('nav.settings')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.byType(VaultPage), findsNothing);
      await tester.pumpAndSettle();

      // Shell-to-root full-screen transition (e.g. Vault -> Security)
      app.container.read(routerProvider).go('/vault');
      await tester.pumpAndSettle();
      expect(find.byType(VaultPage), findsOneWidget);

      app.container.read(routerProvider).go(securityPath);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byType(SecurityPage), findsOneWidget);
      expect(find.byType(VaultPage), findsNothing);
      expect(find.byType(AppTabBar), findsNothing);
      await tester.pumpAndSettle();
    });

    testWidgets('do not keep the lock screen behind the shell while unlocking on Android', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final app = TestApp();
        await tester.runAsync(() => app.createVault('pw'));
        await app.pump(tester);
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
        await tester.pump();

        final session = await app.vaultStore.unlockAnyVault('pw', app.vaults.startingVault());
        await app.controller.open(session);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byType(VaultPage), findsOneWidget);
        expect(find.byType(LockScreen), findsNothing);
        await tester.pumpAndSettle();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('keep one Add button, named Add, on every tab', (tester) async {
      final app = TestApp();
      await tester.runAsync(() => app.createVault('pw'));
      await app.pump(tester);
      await app.unlock(tester, 'pw');

      // In the tab bar: an empty tab offers its own buttons
      final add = find.descendant(of: find.byType(AppTabBar), matching: find.bySemanticsLabel(t('nav.add')));
      for (final tab in AppTab.values) {
        app.container.read(routerProvider).go(tab.path);
        await tester.pumpAndSettle();
        expect(add, findsOneWidget, reason: tab.name);
      }
    });

    testWidgets('send the old /codes and /backup paths to the recovery codes on Codes', (tester) async {
      final app = TestApp();
      await tester.runAsync(() => app.createVault('pw'));
      await app.pump(tester);
      await app.unlock(tester, 'pw');
      AccountsPage page() => tester.widget<AccountsPage>(find.byType(AccountsPage));

      app.container.read(routerProvider).go('/codes');
      await tester.pumpAndSettle();
      expect(location(app), '/accounts');
      expect(page().recovery, isTrue);

      app.container.read(routerProvider).go('/backup?open=go&at=2');
      await tester.pumpAndSettle();
      expect(location(app), '/accounts');
      expect((page().openBackup, page().recovery, page().request), ('go', false, '2'));

      app.container.read(routerProvider).go('/backup');
      await tester.pumpAndSettle();
      expect((page().openBackup, page().recovery), (null, true));
    });

    test('belong to the location', () {
      expect(AppTab.of('/'), AppTab.vault);
      expect(AppTab.of('/vault'), AppTab.vault);
      expect(AppTab.of('/accounts'), AppTab.codes);
      expect(AppTab.of('/backup'), AppTab.codes);
      expect(AppTab.of('/generator'), AppTab.generator);
      expect(AppTab.of('/about'), AppTab.settings);
      expect(AppTab.of('/terms'), AppTab.settings);
    });
  });

  group('the look', () {
    testWidgets('follows the phone until one is chosen', (tester) async {
      final app = TestApp();
      await app.pump(tester);
      expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode, ThemeMode.system);

      app.container.read(themeChoiceProvider.notifier).choose(ThemeChoice.light);
      await tester.pumpAndSettle();

      expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode, ThemeMode.light);
      expect(app.store.getItem(keyTheme), 'light');
    });

    testWidgets('survives a reset of every vault, as the language does', (tester) async {
      final app = TestApp();
      await tester.runAsync(() => app.createVault('pw'));
      await app.pump(tester);
      app.container.read(themeChoiceProvider.notifier).choose(ThemeChoice.dark);

      app.vaultStore.wipeVault();

      expect(app.store.getItem(keyTheme), 'dark');
    });
  });

  testWidgets('shows the toasts the vault controller asks for', (tester) async {
    final app = TestApp();
    await app.pump(tester);

    app.container.read(toastsProvider.notifier).show('Saved', severity: ToastSeverity.success);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Saved'), findsOneWidget);
  });

  group('auto-lock', () {
    testWidgets('locks after the minutes chosen without a touch', (tester) async {
      var now = testNow;
      final app = TestApp()..now = () => now;
      await tester.runAsync(() => app.createVault('pw'));
      await app.pump(tester);
      await app.unlock(tester, 'pw');
      expect(app.container.read(prefsProvider).autoLockMinutes, 5);

      now = now.add(const Duration(minutes: 4));
      await tester.pump(const Duration(minutes: 4));
      expect(app.state.phase, VaultPhase.unlocked);

      now = now.add(const Duration(minutes: 1, seconds: 1));
      await tester.pump(const Duration(minutes: 1, seconds: 1));
      await tester.pumpAndSettle();

      expect(app.state.phase, VaultPhase.locked);
      expect(find.byType(LockScreen), findsOneWidget);
    });

    testWidgets('counts a touch as activity', (tester) async {
      var now = testNow;
      final app = TestApp()..now = () => now;
      await tester.runAsync(() => app.createVault('pw'));
      await app.pump(tester);
      await app.unlock(tester, 'pw');

      now = now.add(const Duration(minutes: 4));
      await tester.pump(const Duration(minutes: 4));
      await tester.tapAt(const Offset(200, 300));
      now = now.add(const Duration(minutes: 4));
      await tester.pump(const Duration(minutes: 4));

      expect(app.state.phase, VaultPhase.unlocked);
    });

    testWidgets('locks when the app is hidden, if Settings says so', (tester) async {
      final app = TestApp();
      await tester.runAsync(() => app.createVault('pw'));
      await app.pump(tester);
      await app.unlock(tester, 'pw');
      app.container.read(prefsProvider.notifier).update((p) => p.copyWith(lockOnHide: true));
      await tester.pump();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pumpAndSettle();

      expect(app.state.phase, VaultPhase.locked);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
  });

  testWidgets('offers biometric unlock once, after an unlock', (tester) async {
    final app = TestApp(biometrics: FakeBiometrics());
    await tester.runAsync(() => app.createVault('pw'));
    await app.pump(tester);

    await app.unlock(tester, 'pw');

    expect(app.state.offerBiometric, isFalse);
    expect(app.vaults.active, mainVault);
  });
}
