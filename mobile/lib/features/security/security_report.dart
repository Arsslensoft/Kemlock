// The security reports of the open vault (docs/security-reports.md): core's engine run over the vault's logins, with the data sets
// bundled with the app or refreshed online, and Pwned Passwords counts while the exposed-password check is on and this device
// confirmed it. Everything is worked out on the phone, held in memory and never stored; locking the vault drops it.
//
// The Password health row, the login sheets and the Vault tab's tags read this through [loginHealthProvider]
// (`features/logins/login_health.dart`); the security hub reads the [ReportResult] itself.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/features/reports/report_engine.dart';
import 'package:kemlock_core/features/reports/report_input_builder.dart';
import 'package:kemlock_core/features/reports/report_lists.dart';
import 'package:kemlock_core/features/reports/report_lists_refresh.dart';
import 'package:kemlock_core/features/reports/report_types.dart';

import '../../core/providers.dart';
import '../../core/public_suffixes.dart';
import '../../platform/network.dart';
import '../../vault/vault_controller.dart';
import '../breaches/hibp.dart';
import '../breaches/pwned_passwords.dart';
import '../links/link_account.dart';
import '../lock/password_strength.dart';
import '../spaces/hidden_passwords.dart';
import 'report_settings.dart';
import 'security_local.dart';

/// Where the bundled copies of the data sets are: core's `data/reports`, byte for byte.
const reportDataFolder = 'assets/data/reports';

Future<ReportLists>? _bundled;

/// The three lists that ship with the app, read from [bundle] (the app's own by default) the first time they are needed. At about
/// 270 kB they would only slow down every start.
Future<ReportLists> loadBundledReportLists({AssetBundle? bundle}) async {
  if (bundle != null) return _readLists(bundle);
  try {
    return await (_bundled ??= _readLists(rootBundle));
  } catch (_) {
    _bundled = null;
    rethrow;
  }
}

Future<ReportLists> _readLists(AssetBundle bundle) async {
  Future<Object?> read(String name) async => jsonDecode(await bundle.loadString('$reportDataFolder/$name.json', cache: false));
  return ReportLists.fromJson(breaches: await read('breaches'), twoFactor: await read('two_factor'), passkeys: await read('passkeys'));
}

/// The lists that ship with the app. Tests put smaller ones in their place.
final bundledReportListsProvider = FutureProvider<ReportLists>((ref) => loadBundledReportLists());

/// The refresh of the lists, through the client and user agent every Have I Been Pwned request uses: a gated one, which makes no
/// request while offline mode is on.
final reportListsRefreshProvider = Provider<ReportListsRefresh>(
  (ref) => ReportListsRefresh(
    client: ref.watch(hibpClientProvider),
    userAgent: () => ref.read(hibpUserAgentProvider.future),
    store: ref.watch(keyValueStoreProvider),
    now: ref.watch(clockProvider),
  ),
);

/// The lists in use: the copies that ship with the app, or the ones an online refresh stored where those are later. Loaded on first
/// watch, and again when a refresh stores a list.
final reportListsProvider = FutureProvider<ReportLists>((ref) async {
  final refresh = ref.watch(reportListsRefreshProvider);
  watchKeys(ref, [keyReportBreaches, keyReportTwoFactor, keyReportPasskeys]);
  return refresh.inUse(await ref.watch(bundledReportListsProvider.future));
});

/// Runs the online refresh for the open vault: only while the synced `listRefresh` is on and offline mode is off, and, unless
/// [force], when the last one is a day old. The lists in use follow by themselves when a newer one is stored.
Future<Set<ReportList>> updateReportLists(WidgetRef ref, {bool force = false}) async {
  if (ref.read(offlineProvider) || !ref.read(listRefreshProvider)) return const {};
  final ReportLists current;
  try {
    current = await ref.read(reportListsProvider.future);
  } catch (_) {
    return const {};
  }
  return ref.read(reportListsRefreshProvider).run(current, listRefresh: true, offline: false, force: force);
}

/// What Pwned Passwords said of the vault's passwords: how many times each leaked one was seen, and how many couldn't be asked
/// about.
class PwnedAnswers {
  const PwnedAnswers({this.counts = const {}, this.failed = 0});

  static const none = PwnedAnswers();

  /// By password; only the passwords seen at least once.
  final Map<String, int> counts;
  final int failed;
}

/// What Pwned Passwords answered this session, by the SHA-256 of each password asked about, so each is asked once; never stored.
/// A vault opened again asks afresh, and "Check now" asks again.
final pwnedAnswerCacheProvider = Provider<Map<String, int>>((ref) {
  ref.watch(vaultControllerProvider.select((state) => state.session));
  return {};
});

/// The requests to Pwned Passwords under way this session, by prefix, so a run that starts while another waits (the logins changed,
/// as when sync merges right after the vault opens) joins them instead of asking again.
final pwnedInFlightProvider = Provider<Map<String, Future<Map<String, int>>>>((ref) {
  ref.watch(vaultControllerProvider.select((state) => state.session));
  return {};
});

String _digest(String password) => sha256.convert(utf8.encode(password)).toString();

/// The leaked passwords of the open vault, asked while the exposed-password check is on and confirmed on this phone and offline
/// mode is off: one request for each distinct five-character prefix of the passwords' SHA-1, in a shuffled order and with
/// padding, never a password. Off, unconfirmed or offline, none, and nothing is sent. A password the service couldn't tell of is
/// asked again next time.
final pwnedCountsProvider = FutureProvider<PwnedAnswers>((ref) async {
  if (ref.watch(exposedCheckProvider) != ExposedCheck.on) return PwnedAnswers.none;
  final logins = ref.watch(vaultControllerProvider.select((state) => state.logins));
  // A hidden password is never sent, not even as the five characters of its hash, and whether it was breached would tell something
  // about it
  final hidden = ref.watch(hiddenPasswordsProvider);
  final cache = ref.watch(pwnedAnswerCacheProvider);
  final passwords = {
    for (final login in logins)
      if (!hidden.hides(login) && (login.password?.isNotEmpty ?? false)) login.password!,
  };
  final missing = [
    for (final password in passwords)
      if (!cache.containsKey(_digest(password))) password,
  ];
  var failed = 0;
  if (missing.isNotEmpty) {
    // Asking stops, and what was found is dropped, once the vault locked or another one opened, the check was turned off or this
    // phone said "Not on this device", or this provider ran again
    final session = ref.read(vaultControllerProvider).session;
    bool allowed() =>
        ref.mounted && identical(ref.read(vaultControllerProvider).session, session) && ref.read(exposedCheckProvider) == ExposedCheck.on;
    final answer = await ref.read(pwnedPasswordsProvider).countsOf(missing, allowed: allowed, inFlight: ref.read(pwnedInFlightProvider));
    if (!allowed()) return PwnedAnswers.none;
    for (final password in missing) {
      if (!answer.failed.contains(password)) cache[_digest(password)] = answer.counts[password] ?? 0;
    }
    failed = answer.failed.length;
  }
  return PwnedAnswers(
    counts: {
      for (final password in passwords)
        if ((cache[_digest(password)] ?? 0) > 0) password: cache[_digest(password)]!,
    },
    failed: failed,
  );
});

/// Asks Pwned Passwords again about every password, and refreshes the lists when that is on, for "Check now".
Future<void> checkNow(WidgetRef ref) async {
  ref.read(pwnedAnswerCacheProvider).clear();
  ref.invalidate(pwnedCountsProvider);
  await Future.wait([
    ref.read(pwnedCountsProvider.future).then<void>((_) {}, onError: (Object _) {}),
    updateReportLists(ref, force: true).then<void>((_) {}, onError: (Object _) {}),
  ]);
}

/// The data the engine reads, from the lists in use and the Public Suffix List; null until they are loaded.
final reportDataProvider = Provider<ReportData?>((ref) {
  final lists = ref.watch(reportListsProvider).value;
  if (lists == null) return null;
  return lists.toData(SiteMatcher(suffixes: ref.watch(publicSuffixListProvider).value));
});

/// The findings of the open vault's logins, or null while the vault is locked or the data and the estimator are loading.
final securityReportProvider = Provider<ReportResult?>((ref) {
  final (unlocked, logins, passkeys, accounts) = ref.watch(
    vaultControllerProvider.select((state) => (state.isUnlocked, state.logins, state.passkeys, state.accounts)),
  );
  final data = ref.watch(reportDataProvider);
  final strength = ref.watch(strengthDataProvider).value;
  if (!unlocked || data == null || strength == null) return null;
  if (logins.isEmpty) return const ReportResult();
  // A hidden password takes no part in "reused", "weak" or "exposed": that a login shares its password with one the member can
  // read, or how strong it is, would tell what it is
  final hidden = ref.watch(hiddenPasswordsProvider);
  final input = reportInputFromVault(
    logins: logins,
    passkeys: passkeys,
    accounts: accounts,
    sites: SiteMatcher(suffixes: ref.watch(publicSuffixListProvider).value),
    now: ref.watch(clockProvider)().millisecondsSinceEpoch,
    oldPasswordDays: ref.watch(reportSettingsProvider.select((settings) => settings.oldPasswordDays.value)),
    hiddenPasswordIds: hidden.hiddenIds(logins),
    pwned: ref.watch(pwnedCountsProvider).value?.counts ?? const {},
    data: data,
    deviceIgnores: ref.watch(localHealthIgnoreProvider),
    account: ref.watch(linkAccountProvider),
  );
  return report(input, strength: strength);
});
