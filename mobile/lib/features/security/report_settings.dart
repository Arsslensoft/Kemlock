// The report settings an account syncs (docs/security-reports.md, section 7), as the screens read and change them: the exposed
// password check (`leakCheck`) and the online refresh of the report lists (`listRefresh`). They live in the vault's one `settings`
// item, so every device of the account sees them; the exposed check also needs this device's own agreement before it sends
// anything (`security_local.dart`).
//
// They were device preferences once (`Prefs.leakCheck`, `Prefs.breachRefresh`). A vault that had either on moves them into the
// synced item the first time it opens here, and a device that had the check on counts as having agreed to it.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/models/report_settings.dart';

import '../../platform/network.dart' show offlineProvider;
import '../../vault/vault_controller.dart';
import '../settings/prefs.dart';
import '../sync/sync_store.dart' show syncProvider;
import 'security_local.dart';

/// The id of the open vault's settings item: the account's, when the vault syncs to a Klavidor Server, else the vault's own.
String reportSettingsId(Ref ref) =>
    reportSettingsIdFor(ref.read(syncProvider).settings?.kemlock?.accountId, ref.read(vaultControllerProvider).vault.id);

/// The open vault's report settings: the item or items it holds merged, or the defaults while none is written.
final reportSettingsProvider = Provider<ReportSettings>((ref) {
  final held = ref.watch(vaultControllerProvider.select((state) => state.reportSettings));
  if (held.isEmpty) return ReportSettings.defaults(reportSettingsId(ref));
  return held.skip(1).fold(held.first, (merged, item) => merged.merge(item));
});

/// Whether the exposed-password check is on for the account (each device still confirms it for itself).
final leakCheckProvider = Provider<bool>((ref) => ref.watch(reportSettingsProvider.select((settings) => settings.leakCheck.value)));

/// Whether the report lists are refreshed online.
final listRefreshProvider = Provider<bool>((ref) => ref.watch(reportSettingsProvider.select((settings) => settings.listRefresh.value)));

/// After how many days a password counts as old (the synced `oldPasswordDays`); 0 turns the report off.
final oldPasswordDaysProvider = Provider<int>(
  (ref) => ref.watch(reportSettingsProvider.select((settings) => settings.oldPasswordDays.value)),
);

/// The choices Settings offers for [oldPasswordDaysProvider], the last of them off.
const oldPasswordChoices = [90, 180, 365, 730, 0];

/// Sets after how many days a password counts as old, for the account; 0 is off.
Future<bool> setOldPasswordDays(WidgetRef ref, int days) =>
    ref.read(vaultControllerProvider.notifier).changeReportSettings(oldPasswordDays: days);

/// What the exposed-password check does on this phone right now.
enum ExposedCheck {
  /// The synced setting is off.
  off,

  /// On for the account, and this phone hasn't been asked: it sends nothing until the person agrees.
  needsConfirmation,

  /// On for the account, and the person chose not to run it on this phone.
  declined,

  /// On and confirmed, and offline mode holds the requests back.
  offline,

  /// On and confirmed: Pwned Passwords is asked.
  on,
}

final exposedCheckProvider = Provider<ExposedCheck>((ref) {
  if (!ref.watch(leakCheckProvider)) return ExposedCheck.off;
  return switch (ref.watch(deviceLeakChoiceProvider)) {
    DeviceLeakChoice.notAsked => ExposedCheck.needsConfirmation,
    DeviceLeakChoice.declined => ExposedCheck.declined,
    DeviceLeakChoice.confirmed => ref.watch(offlineProvider) ? ExposedCheck.offline : ExposedCheck.on,
  };
});

/// Turns the exposed-password check [on] or off, for the account. Turning it on is the person's own doing on this device, so this
/// device counts as having agreed; turning it off clears this device's agreement now and every other device's as the setting
/// reaches it (`reportSettingsEffectsProvider`).
///
/// While no vault is open (the setup screen, and a screen shown over the lock screen) there is no synced item to write: the choice
/// goes to the vault's device preferences, `Prefs.leakCheck`, and moves into the synced item when the vault opens
/// ([migrateReportPrefs]).
///
/// It is called without waiting from sheets that close, so everything it needs is taken from [ref] before the first await: the
/// widget may be gone by the time the vault has saved.
Future<bool> setLeakCheck(WidgetRef ref, bool on) async {
  final prefs = ref.read(prefsProvider.notifier);
  final controller = ref.read(vaultControllerProvider.notifier);
  final answer = ref.read(deviceLeakAnswerProvider);
  if (!ref.read(vaultControllerProvider).isUnlocked) {
    prefs.update((prefs) => prefs.copyWith(leakCheck: on));
    return true;
  }
  final saved = await controller.changeReportSettings(leakCheck: on);
  if (!saved) return false;
  if (!on) prefs.update((prefs) => prefs.copyWith(leakCheck: false));
  // The new synced value is written first, so the answer carries the stamp it has now
  if (on) {
    answer.confirm();
  } else {
    answer.clear();
  }
  return true;
}

/// Whether the exposed-password check is on and agreed to on this device, as the screens that take a new master password show it
/// on their checkbox: the synced setting confirmed here (also while offline mode holds the requests back), or a choice waiting in
/// the device preferences for a vault to open.
bool leakCheckIsOnHere(WidgetRef ref) {
  final prefs = ref.read(prefsProvider);
  final check = ref.read(exposedCheckProvider);
  return prefs.leakCheck || check == ExposedCheck.on || check == ExposedCheck.offline;
}

/// Turns the synced refresh of the report lists [on] or off.
Future<bool> setListRefresh(WidgetRef ref, bool on) => ref.read(vaultControllerProvider.notifier).changeReportSettings(listRefresh: on);

/// What a vault's device preferences said before the settings were synced, moved into the synced item once: a `leakCheck` and a
/// `breachRefresh` that were on are written as on, this device counts as having agreed to the check, and the preferences let go
/// of them. A field is written only while nobody ever set it (`changedAt == 0`, as the browser does): a synced value, on or off,
/// was chosen on purpose and is newer than a preference of this phone, so an "off" set on another device is never turned back on.
/// Nothing is written for a vault that had neither on. True when it moved the preferences.
Future<bool> migrateReportPrefs(Ref ref) async {
  final prefs = ref.read(prefsProvider);
  if (!prefs.leakCheck && !prefs.breachRefresh) return false;
  final settings = ref.read(reportSettingsProvider);
  final leak = prefs.leakCheck && settings.leakCheck.changedAt == 0;
  final refresh = prefs.breachRefresh && settings.listRefresh.changedAt == 0;
  if (leak || refresh) {
    final saved = await ref
        .read(vaultControllerProvider.notifier)
        .changeReportSettings(leakCheck: leak ? true : null, listRefresh: refresh ? true : null);
    if (!saved) return false;
  }
  // A device that had the check on had agreed to it: nothing is asked again here, unless the account has it off
  if (prefs.leakCheck && ref.read(reportSettingsProvider).leakCheck.value) ref.read(deviceLeakAnswerProvider).confirm();
  ref.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(leakCheck: false, breachRefresh: false));
  return true;
}

/// Whether [settings], the items a vault holds merged, say the exposed-password check is on.
bool leakCheckOf(List<ReportSettings> settings) =>
    settings.isNotEmpty && settings.reduce((merged, item) => merged.merge(item)).leakCheck.value;

/// The two things that follow the synced settings for as long as a vault is open, read once by the app's shell: a vault that
/// just opened with report preferences of the old kind moves them into the synced item, and a synced `leakCheck` that turns
/// false while the vault is open takes this device's answer to the check's question with it, so it asks again the next time the
/// check is turned on.
///
/// The second reads the vault's state itself, both sides of the change, and not the derived provider: opening and locking a vault
/// change the setting from and to its default in one step with whether the vault is open, and that is not the person turning the
/// check off.
final reportSettingsEffectsProvider = Provider<void>((ref) {
  ref.listen(vaultControllerProvider.select((state) => state.isUnlocked), (_, unlocked) {
    // After the build: a provider may not change another while it is being made, and the first call comes from its creation
    if (unlocked) unawaited(Future<void>.microtask(() => migrateReportPrefs(ref)));
  }, fireImmediately: true);
  ref.listen(vaultControllerProvider.select((state) => (state.isUnlocked, leakCheckOf(state.reportSettings))), (was, now) {
    if (was != null && was.$1 && was.$2 && now.$1 && !now.$2) {
      ref.read(deviceLeakAnswerProvider).clear();
    }
  });
});
