// The notification for a refreshed breach list that hits a login (docs/security-reports.md, section 4, "Notifications for a refreshed
// list"): when the online refresh of the lists stores a newer one and the report made with it has a `compromisedSite` finding the last
// report had not, the phone says how many logins are on a breached site, and nothing more: no login, no website, no breach.
//
// The findings the last report had are kept for the vault, sealed to its key pair like the dismissals of shared items, since they name
// logins. A vault that has none yet (the first report it makes here) stores them and notifies nothing. The notification goes through the
// same switch, permission and notification code as the key reminders, and a hidden vault gets none.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/features/reports/report_links.dart';
import 'package:kemlock_core/features/reports/report_lists.dart';
import 'package:kemlock_core/features/reports/report_types.dart';

import '../../i18n/messages.dart';
import '../../platform/reminders.dart';
import '../../vault/vault_controller.dart';
import '../../vault/vault_providers.dart';
import '../../vault/vault_store.dart' show VaultSession;
import '../keys/key_reminders.dart' show notificationId;
import '../settings/prefs.dart';
import 'security_report.dart';

/// Where a vault keeps the `compromisedSite` findings its last report had, sealed: `[{"kind", "itemIds", "context"}]`.
const keyListHits = 'backmycodes_report_list_hits';

List<Map<String, Object?>> listHitsToJson(Iterable<Finding> findings) => [
  for (final finding in findings)
    if (finding.kind == FindingKind.compromisedSite) {'kind': finding.kind, 'itemIds': finding.itemIds, 'context': finding.context},
];

/// The findings [json] holds, or null when it is not a list of them.
List<Finding>? listHitsFromJson(Object? json) {
  if (json is! List<Object?>) return null;
  return [
    for (final item in json)
      if (item is Map<String, Object?>) Finding.fromJson(item),
  ];
}

/// The id of the notification of [vaultId]'s list hits: one for each vault, so a new one replaces the last.
int listHitNotificationId(String vaultId) => notificationId('$vaultId|list-hits');

/// Tells whether the report just made is the first after a refresh of the lists, and notifies of the logins it newly hits.
class ListHitTracker {
  ListHitTracker(this._ref) {
    reset();
  }

  final Ref _ref;
  Future<void> _tail = Future.value();
  ReportLists? _lists;
  var _refreshed = false;

  /// Takes the lists in use now as the ones the vault's reports are made with: a vault opened, or another one.
  void reset() {
    _lists = _ref.read(reportListsProvider).value;
    _refreshed = false;
  }

  /// Notes the lists in use. They are another object once a refresh stored a newer one, which the next report is the first to use.
  void listsInUse(ReportLists lists) {
    if (_lists != null && !identical(_lists, lists)) _refreshed = true;
    _lists = lists;
  }

  /// One report at a time, in the order they were made.
  Future<void> seen(ReportResult result) {
    // The lists this report was made with, in case the listener of the lists has not been told yet
    if (_ref.read(reportListsProvider).value case final current?) listsInUse(current);
    final refreshed = _refreshed;
    _refreshed = false;
    // The vault the report was made for, as it is now: what runs later may find another one open
    final state = _ref.read(vaultControllerProvider);
    final session = state.session;
    final vault = state.vault;
    final run = _tail.then((_) => _seen(result, refreshed: refreshed, session: session, vault: vault));
    _tail = run.catchError((Object _) {});
    return _tail;
  }

  /// Whether the vault the report was made for is still the one open, and still one that leaves a record and notifications: a hidden
  /// vault leaves no trace on the phone, not even a sealed record of its findings.
  bool _stillOpen(VaultSession? session, VaultInfo vault) {
    final now = _ref.read(vaultControllerProvider);
    if (session == null || !identical(now.session, session) || now.vault.hidden) return false;
    return _ref.read(vaultRegistryProvider).isListed(vault.id);
  }

  Future<void> _seen(ReportResult result, {required bool refreshed, required VaultSession? session, required VaultInfo vault}) async {
    if (session == null || !_stillOpen(session, vault)) return;

    final store = _ref.read(vaultStoreProvider);
    final List<Finding>? before;
    try {
      before = listHitsFromJson(await store.loadEncryptedValue(keyListHits, session));
    } on Object {
      // What can't be opened is left as it is: a notification is never worth writing over it
      return;
    }
    final after = result.findings.where((finding) => finding.kind == FindingKind.compromisedSite).toList();
    final changed = before == null || before.map((finding) => finding.id).join('|') != after.map((finding) => finding.id).join('|');
    if (changed && _stillOpen(session, vault)) {
      await store.saveEncryptedValue(keyListHits, listHitsToJson(after), session);
    }
    // The first report of a vault stores the findings and says nothing
    if (before == null || !refreshed) return;
    final fresh = newCompromisedSites(before, after);
    if (fresh.isNotEmpty && _stillOpen(session, vault)) await _notify(fresh.length, vault);
  }

  /// Shows the count, while the vault is one that gets notifications and the person turned them on (the key reminders' switch, which
  /// asked the phone for permission).
  Future<void> _notify(int count, VaultInfo vault) async {
    if (!_ref.read(prefsProvider).keyReminders) return;
    final messages = _ref.read(messagesProvider);
    await _ref
        .read(remindersProvider)
        .show(
          id: listHitNotificationId(vault.id),
          title: messages.t('reminders.hits.title'),
          body: messages.t('reminders.hits.body', {'count': count}),
        );
  }
}

/// What follows the reports for as long as a vault is open, read once by the app's shell: each report is compared with the last one
/// of the vault when the lists were just refreshed.
final listHitEffectsProvider = Provider<void>((ref) {
  final tracker = ListHitTracker(ref);
  ref.listen(vaultControllerProvider.select((state) => state.session), (_, _) => tracker.reset());
  ref.listen(reportListsProvider, (_, lists) {
    if (lists.value case final value?) tracker.listsInUse(value);
  });
  ref.listen(securityReportProvider, (_, result) {
    if (result != null) unawaited(tracker.seen(result));
  }, fireImmediately: true);
});
