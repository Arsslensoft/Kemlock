// The reports of the spaces the account manages (docs/security-reports.md, section 13): which spaces those are, and the report of one,
// worked out on the phone with core's engine over the items the person manages. Nothing about it is stored or sent: the critical
// sites are the only part the server holds (sealed), and the page reads them (`SpaceReportsSource`).
//
// Who manages a space comes from the chain this phone verified and compared (`spacePoliciesProvider`), so a space that was never
// read, or whose fingerprint wasn't compared, has no report. An item is covered when its collection is one the person manages (or
// the person is an Owner or Admin), and its password is hidden from the engine when the person's grants of the collection hide it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/features/reports/report_engine.dart';
import 'package:kemlock_core/features/reports/report_input_builder.dart';
import 'package:kemlock_core/features/reports/report_types.dart';
import 'package:kemlock_core/features/reports/space_report.dart' show SpaceReport, groupSpaceReport;
import 'package:kemlock_core/features/reports/space_report_access.dart';

import '../../core/providers.dart';
import '../../core/public_suffixes.dart';
import '../../models/vault_entry.dart';
import '../../vault/vault_controller.dart';
import '../links/link_account.dart';
import '../lock/password_strength.dart';
import '../spaces/hidden_passwords.dart';
import '../spaces/server_spaces_list.dart';
import '../spaces/space_overview.dart' show shortId;
import '../spaces/space_policies_provider.dart';
import '../spaces/space_reports_source.dart';
import '../spaces/space_scope.dart' show serverSpaceUuidOrNull;
import '../spaces/space_state.dart';
import 'report_settings.dart';
import 'security_local.dart';
import 'security_report.dart';

/// The source of the open vault's space reports, or null when it has none: no Klavidor Server, none open (locked, or offline mode).
/// A test overrides it.
final spaceReportsSourceProvider = Provider<SpaceReportsSource?>((ref) {
  final source = ref.watch(serverSpacesSourceProvider);
  return source is SpaceReportsSource ? source as SpaceReportsSource : null;
});

/// The UUID the server knows the space of [entry] by, or null for an item of the vault's own. A moved WebDAV space keeps its WebDAV id
/// on the phone and its chain reports under this one.
String? spaceUuidOf(VaultEntry<Object?> entry) {
  final id = entry.spaceId;
  return id == null || id.isEmpty ? null : serverSpaceUuidOrNull(id);
}

/// A space the account runs a report for, with the verified chain that says so.
typedef ReportableSpace = ({String id, String name, SpaceState chain, String account});

/// The spaces whose report the account may run (`canRunSpaceReport`), by name. Only the chains this phone verified and compared are
/// known, so a space that was not read since the vault opened is not here.
final reportableSpacesProvider = Provider<List<ReportableSpace>>((ref) {
  final spaces = ref.watch(spacePoliciesProvider).spaces;
  return [
    for (final MapEntry(:key, :value) in spaces.entries)
      if (value.applies && canRunSpaceReport(value.chain, value.account))
        (id: key, name: value.name ?? shortId(key), chain: value.chain, account: value.account),
  ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
});

/// What the space report page reads: the report grouped by site, which names items by id and holds no password, and which items it
/// covers. The page takes each item from the open vault by its id.
typedef SpaceReportView = ({
  SpaceReport report,
  Set<String> loginIds,
  Set<String> datedIds,

  /// How many of the logins in the report have a password the person's grants hide from them.
  int hiddenLogins,
});

/// Which space's report, with the critical websites that mark it, as the page has them: their domains joined by a line feed, which
/// no domain holds. A record of strings is the key, so the same list is the same report.
typedef SpaceReportKey = ({String space, String critical});

SpaceReportKey spaceReportKey(String space, Iterable<String> criticalSites) => (space: space, critical: criticalSites.join('\n'));

/// The report of a space over the items its managers cover, with the critical websites of [SpaceReportKey], or null while the vault is
/// locked, the data and the estimator load, or when the account doesn't run a report for the space.
///
/// It is made for the page that reads it and goes with that page: the engine's input holds every covered login's password, and the
/// leaked-password counts are by password, so neither is kept past the report. What it returns names items by id.
final spaceReportProvider = Provider.autoDispose.family<SpaceReportView?, SpaceReportKey>((ref, key) {
  final space = key.space;
  ReportableSpace? target;
  for (final candidate in ref.watch(reportableSpacesProvider)) {
    if (candidate.id == space) target = candidate;
  }
  final (unlocked, logins, accounts, cards, identities, keys, passkeys) = ref.watch(
    vaultControllerProvider.select(
      (state) => (state.isUnlocked, state.logins, state.accounts, state.cards, state.identities, state.keys, state.passkeys),
    ),
  );
  final data = ref.watch(reportDataProvider);
  final strength = ref.watch(strengthDataProvider).value;
  if (target == null || !unlocked || data == null || strength == null) return null;
  final collections = ref.watch(hiddenPasswordsProvider.select((hidden) => hidden.spaces[space]?.collections)) ?? const <String, String>{};
  bool inSpace(VaultEntry<Object?> entry) => spaceUuidOf(entry) == space;
  final scope = spaceReportScope(
    state: target.chain,
    member: target.account,
    itemCollections: collections,
    itemIds: [
      for (final entry in <VaultEntry<Object?>>[...logins, ...accounts, ...cards, ...identities, ...keys, ...passkeys])
        if (inSpace(entry)) entry.id,
    ],
  );
  List<T> covered<T extends VaultEntry<Object?>>(List<T> items) => [
    for (final item in items)
      if (inSpace(item) && scope.itemIds.contains(item.id)) item,
  ];
  final spaceLogins = covered(logins);
  final spaceCards = covered(cards);
  final spaceIdentities = covered(identities);
  final spaceKeys = covered(keys);
  // The same passwords the vault's own report asked about, less the ones this person's grants hide from the report
  final answers = ref.watch(pwnedCountsProvider).value ?? PwnedAnswers.none;
  final pwned = {
    for (final login in spaceLogins)
      if (!scope.hiddenPasswordIds.contains(login.id) && (login.password?.isNotEmpty ?? false) && answers.countOf(login.password!) > 0)
        login.password!: answers.countOf(login.password!),
  };
  final input = reportInputFromVault(
    logins: spaceLogins,
    // A passkey of the space counts as it does in the vault's own report: its site is one the space's logins could sign in to with it
    passkeys: covered(passkeys),
    accounts: covered(accounts),
    cards: spaceCards,
    identities: spaceIdentities,
    keys: spaceKeys,
    sites: SiteMatcher(suffixes: ref.watch(publicSuffixListProvider).value),
    now: ref.watch(clockProvider)().millisecondsSinceEpoch,
    oldPasswordDays: ref.watch(oldPasswordDaysProvider),
    hiddenPasswordIds: scope.hiddenPasswordIds,
    pwned: pwned,
    data: data,
    deviceIgnores: ref.watch(localHealthIgnoreProvider),
    account: ref.watch(linkAccountProvider),
  );
  final empty = spaceLogins.isEmpty && spaceCards.isEmpty && spaceIdentities.isEmpty && spaceKeys.isEmpty;
  final result = empty ? const ReportResult() : report(input, strength: strength);
  return (
    report: groupSpaceReport(
      input: input,
      result: result,
      criticalSites: key.critical.isEmpty ? const <String>[] : key.critical.split('\n'),
    ),
    loginIds: {for (final login in spaceLogins) login.id},
    datedIds: {
      for (final item in <VaultEntry<Object?>>[...spaceCards, ...spaceIdentities, ...spaceKeys]) item.id,
    },
    hiddenLogins: spaceLogins.where((login) => scope.hiddenPasswordIds.contains(login.id)).length,
  );
});
