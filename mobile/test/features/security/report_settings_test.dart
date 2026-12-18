import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/security/report_settings.dart';
import 'package:kemlock/features/security/security_local.dart';
import 'package:kemlock/features/settings/prefs.dart';
import 'package:kemlock/vault/report_settings_store.dart';
import 'package:kemlock_core/models/report_settings.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import '../breaches/breach_list_test.dart' show hibpFixture;
import '../breaches/fake_hibp.dart';

/// A vault whose settings the test sets before the app starts, then open on Settings.
Future<TestApp> _open(
  WidgetTester tester, {
  Map<String, Object?>? prefs,
  ReportSettings Function(String vaultId)? settings,
  String? deviceAnswer,
  int answerStamp = 1,
}) async {
  tester.view.physicalSize = const Size(800, 3800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final app = TestApp();
  await tester.runAsync(() async {
    final session = await app.createVault('pw');
    if (settings != null) await app.vaultStore.saveSettings([settings(app.vaults.active)], session);
  });
  if (prefs != null) app.store.setItem(prefsKey, jsonEncode(prefs));
  if (deviceAnswer != null) {
    app.store.setItem(keyLeakConfirmation, jsonEncode({'choice': deviceAnswer, 'stamp': answerStamp}));
  }
  // A vault whose list refresh is on asks Have I Been Pwned and 2FA Directory: a fake of them answers, and nothing real is called
  await app.pump(tester, overrides: FakeHibp(hibpFixture()).overrides);
  await app.unlock(tester, 'pw');
  await tester.pumpAndSettle();
  return app;
}

// docs/security-reports.md, section 7
void main() {
  group('the old device preferences', () {
    testWidgets('move into the synced settings when the vault opens, and this phone counts as having agreed', (tester) async {
      final app = await _open(tester, prefs: {'leakCheck': true, 'breachRefresh': true, 'lockOnHide': true});

      final settings = app.container.read(reportSettingsProvider);
      expect(settings.leakCheck.value, isTrue);
      expect(settings.listRefresh.value, isTrue);
      expect(settings.leakCheck.changedAt, testNow.millisecondsSinceEpoch);
      expect(settings.id, localSettingsItemId(app.vaults.active));
      expect(app.state.reportSettings, hasLength(1));
      expect(app.container.read(deviceLeakChoiceProvider), DeviceLeakChoice.confirmed);
      expect(app.container.read(exposedCheckProvider), ExposedCheck.on);
      // The preferences let go of both and keep the rest
      final stored = jsonDecode(app.store.getItem(prefsKey)!) as Map<String, Object?>;
      expect(stored, containsPair('lockOnHide', true));
      expect(stored, isNot(contains('leakCheck')));
      expect(stored, isNot(contains('breachRefresh')));
    });

    testWidgets('moves one of them alone, and writes nothing for a vault that had neither', (tester) async {
      final one = await _open(tester, prefs: {'breachRefresh': true});
      expect(one.container.read(leakCheckProvider), isFalse);
      expect(one.container.read(listRefreshProvider), isTrue);
      expect(one.container.read(deviceLeakChoiceProvider), DeviceLeakChoice.notAsked);

      final none = await _open(tester, prefs: {'lockOnHide': true});
      expect(none.state.reportSettings, isEmpty, reason: 'nothing is written until the person changes a setting');
      expect(none.container.read(leakCheckProvider), isFalse);
    });

    testWidgets('are not written over a synced setting that already says so, and the choice still goes', (tester) async {
      final app = await _open(
        tester,
        prefs: {'leakCheck': true},
        settings: (vault) => ReportSettings.defaults(localSettingsItemId(vault)).copyWith(leakCheck: true, now: 5),
      );

      expect(app.container.read(reportSettingsProvider).leakCheck.changedAt, 5, reason: 'the item is as it was');
      expect(app.container.read(deviceLeakChoiceProvider), DeviceLeakChoice.confirmed);
      expect(app.store.getItem(prefsKey), isNot(contains('leakCheck')));
    });

    testWidgets('never turn back on what another device turned off on purpose', (tester) async {
      final app = await _open(
        tester,
        prefs: {'leakCheck': true, 'breachRefresh': true},
        settings: (vault) =>
            ReportSettings.defaults(localSettingsItemId(vault))
                .copyWith(leakCheck: true, listRefresh: true, now: 3)
                .copyWith(leakCheck: false, listRefresh: false, now: 5),
      );

      final settings = app.container.read(reportSettingsProvider);
      expect(settings.leakCheck, const SettingValue(false, 5));
      expect(settings.listRefresh, const SettingValue(false, 5));
      expect(app.container.read(deviceLeakChoiceProvider), DeviceLeakChoice.notAsked);
      expect(app.store.getItem(keyLeakConfirmation), isNull);
      // The preferences still let go of both
      expect(app.store.getItem(prefsKey) ?? '', isNot(contains('leakCheck')));
      expect(app.store.getItem(prefsKey) ?? '', isNot(contains('breachRefresh')));
    });

    testWidgets('are read again from the vault after the app starts again', (tester) async {
      var app = await _open(tester, prefs: {'leakCheck': true});

      app = await app.restart(tester);
      await app.unlock(tester, 'pw');
      await tester.pumpAndSettle();

      expect(app.container.read(leakCheckProvider), isTrue);
      expect(app.container.read(deviceLeakChoiceProvider), DeviceLeakChoice.confirmed);
    });
  });

  group('this phone’s answer', () {
    ReportSettings Function(String) onAt(int at) =>
        (vault) => ReportSettings.defaults(localSettingsItemId(vault)).copyWith(leakCheck: true, now: at);

    testWidgets('counts only while it carries the stamp the synced setting has now', (tester) async {
      final app = await _open(tester, deviceAnswer: 'confirmed', answerStamp: 5, settings: onAt(5));
      expect(app.container.read(deviceLeakChoiceProvider), DeviceLeakChoice.confirmed);
      expect(app.container.read(exposedCheckProvider), ExposedCheck.on);
    });

    testWidgets('given before the setting was turned off and on again elsewhere counts as not asked', (tester) async {
      final app = await _open(tester, deviceAnswer: 'confirmed', answerStamp: 1, settings: onAt(5));
      expect(app.container.read(deviceLeakChoiceProvider), DeviceLeakChoice.notAsked);
      expect(app.container.read(exposedCheckProvider), ExposedCheck.needsConfirmation);
    });

    testWidgets('written by this phone carries the stamp the synced setting has, whichever way it was answered', (tester) async {
      final app = await _open(tester, settings: onAt(5));
      app.container.read(deviceLeakAnswerProvider).decline();
      expect(jsonDecode(app.store.getItem(keyLeakConfirmation)!), {'choice': 'declined', 'stamp': 5});
      app.container.read(deviceLeakAnswerProvider).confirm();
      expect(jsonDecode(app.store.getItem(keyLeakConfirmation)!), {'choice': 'confirmed', 'stamp': 5});
    });
  });

  group('changing a setting', () {
    testWidgets('writes the one item with a stamp for the field that changed, and merges per field', (tester) async {
      final app = await _open(tester);
      expect(app.state.reportSettings, isEmpty);

      expect(await app.controller.changeReportSettings(listRefresh: true), isTrue);
      final first = app.container.read(reportSettingsProvider);
      expect(first.listRefresh, SettingValue(true, testNow.millisecondsSinceEpoch));
      expect(first.leakCheck, const SettingValue(false, 0));

      // The same value again changes nothing
      expect(await app.controller.changeReportSettings(listRefresh: true), isTrue);
      expect(app.state.reportSettings, [first]);

      // Another copy of the item, from a device that turned the check on later, merges in field by field
      final other = ReportSettings.defaults(first.id).copyWith(leakCheck: true, now: testNow.millisecondsSinceEpoch + 1000);
      expect(first.merge(other).leakCheck.value, isTrue);
      expect(first.merge(other).listRefresh.value, isTrue);
    });

    testWidgets('survives locking and unlocking, being in the sealed vault', (tester) async {
      final app = await _open(tester);
      await app.controller.changeReportSettings(leakCheck: true);

      app.controller.lock();
      await tester.pumpAndSettle();
      await app.unlock(tester, 'pw');

      expect(app.container.read(leakCheckProvider), isTrue);
      expect(app.store.getItem(prefsKey) ?? '', isNot(contains('leakCheck')));
    });

    testWidgets('finishes, and this phone agrees, when the widget that asked is gone before the vault has saved', (tester) async {
      final app = await _open(tester);
      // A widget inside the app's own scope: pumping another tree would take the scope away, and the container with it
      late WidgetRef ref;
      final entry = OverlayEntry(
        builder: (context) => Consumer(
          builder: (context, r, child) {
            ref = r;
            return const SizedBox();
          },
        ),
      );
      tester.state<OverlayState>(find.byType(Overlay).first).insert(entry);
      await tester.pump();

      final done = setLeakCheck(ref, true);
      entry.remove();
      await tester.pump();

      expect(await tester.runAsync(() => done), isTrue);
      expect(app.container.read(leakCheckProvider), isTrue);
      expect(app.container.read(deviceLeakChoiceProvider), DeviceLeakChoice.confirmed);
    });

    testWidgets('the setting turning false clears this phone’s answer, and locking does not', (tester) async {
      // The check is on for the account and this phone declined it
      final app = await _open(
        tester,
        deviceAnswer: 'declined',
        settings: (vault) => ReportSettings.defaults(localSettingsItemId(vault)).copyWith(leakCheck: true, now: 1),
      );
      expect(app.container.read(deviceLeakChoiceProvider), DeviceLeakChoice.declined);

      app.controller.lock();
      await tester.pumpAndSettle();
      await app.unlock(tester, 'pw');
      expect(app.container.read(deviceLeakChoiceProvider), DeviceLeakChoice.declined, reason: 'a lock is not the person turning it off');

      await app.controller.changeReportSettings(leakCheck: false);
      await tester.pumpAndSettle();
      expect(app.container.read(deviceLeakChoiceProvider), DeviceLeakChoice.notAsked);
      expect(app.store.getItem(keyLeakConfirmation), isNull);
    });
  });
}
