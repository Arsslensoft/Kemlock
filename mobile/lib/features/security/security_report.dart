// The security reports of the open vault (docs/security-reports.md): core's engine run over the vault's logins, with the data sets
// bundled with the app or refreshed online, and Pwned Passwords counts while the exposed-password check is on and this device
// confirmed it. Everything is worked out on the phone, held in memory and never stored; locking the vault drops it.
//
// The Password health row, the login sheets and the Vault tab's tags read this through [loginHealthProvider]
// (`features/logins/login_health.dart`); the security hub reads the [ReportResult] itself.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' show Random;

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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
import 'report_strength.dart';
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
/// about. It holds no password: the counts are by a keyed digest of the session ([PwnedSession.digest]) and are read back with
/// [countOf], so locking the vault leaves nothing to find in what the provider held.
class PwnedAnswers {
  const PwnedAnswers({this._byDigest = const {}, this.failed = 0, this._digest});

  static const none = PwnedAnswers();

  final Map<String, int> _byDigest;
  final String Function(String password)? _digest;

  /// How many passwords couldn't be asked about.
  final int failed;

  /// How many times Pwned Passwords saw [password], 0 when it wasn't seen or wasn't asked about.
  int countOf(String password) {
    final digest = _digest;
    return digest == null || _byDigest.isEmpty ? 0 : _byDigest[digest(password)] ?? 0;
  }
}

/// What the exposed-password check keeps for one vault session, in memory only: the answers, so each password is asked once, by a
/// digest keyed with a random key made for the session and gone with it (an unsalted hash of a password would let a copy of the
/// memory be tested against a list of guesses), and the requests under way, by prefix, so a run that starts while another waits (the
/// logins changed, as when sync merges right after the vault opens) joins them instead of asking again.
class PwnedSession {
  PwnedSession() : _key = List<int>.generate(32, (_) => Random.secure().nextInt(256));

  final List<int> _key;

  /// The count of each password asked about, by [digest].
  final answers = <String, int>{};

  /// The requests to Pwned Passwords under way, by prefix.
  final inFlight = <String, Future<Map<String, int>>>{};

  String digest(String password) => Hmac(sha256, _key).convert(utf8.encode(password)).toString();
}

/// The open vault session's [PwnedSession]. A vault opened again asks afresh, and "Check now" asks again. It goes with the last
/// thing that reads it, so nothing of it outlives the report that needed it.
final pwnedSessionProvider = Provider.autoDispose<PwnedSession>((ref) {
  ref.watch(vaultControllerProvider.select((state) => state.session));
  return PwnedSession();
});

/// The leaked passwords of the open vault, asked while the exposed-password check is on and confirmed on this phone and offline
/// mode is off: one request for each distinct five-character prefix of the passwords' SHA-1, in a shuffled order and with
/// padding, never a password. Off, unconfirmed or offline, none, and nothing is sent. A password the service couldn't tell of is
/// asked again next time.
///
/// It lives only while something reads it, and the report stops reading it when the vault locks, so its answers don't outlast the
/// session.
final pwnedCountsProvider = FutureProvider.autoDispose<PwnedAnswers>((ref) async {
  if (ref.watch(exposedCheckProvider) != ExposedCheck.on) return PwnedAnswers.none;
  final session = ref.watch(vaultControllerProvider.select((state) => state.session));
  if (session == null) return PwnedAnswers.none;
  final logins = ref.watch(vaultControllerProvider.select((state) => state.logins));
  // A hidden password is never sent, not even as the five characters of its hash, and whether it was breached would tell something
  // about it
  final hidden = ref.watch(hiddenPasswordsProvider);
  final held = ref.watch(pwnedSessionProvider);
  final passwords = {
    for (final login in logins)
      if (!hidden.hides(login) && (login.password?.isNotEmpty ?? false)) login.password!,
  };
  final missing = [
    for (final password in passwords)
      if (!held.answers.containsKey(held.digest(password))) password,
  ];
  var failed = 0;
  if (missing.isNotEmpty) {
    // Asking stops, and what was found is dropped, once the vault locked or another one opened, the check was turned off or this
    // phone said "Not on this device", or this provider ran again
    bool allowed() =>
        ref.mounted && identical(ref.read(vaultControllerProvider).session, session) && ref.read(exposedCheckProvider) == ExposedCheck.on;
    final answer = await ref.read(pwnedPasswordsProvider).countsOf(missing, allowed: allowed, inFlight: held.inFlight);
    if (!allowed()) return PwnedAnswers.none;
    for (final password in missing) {
      if (!answer.failed.contains(password)) held.answers[held.digest(password)] = answer.counts[password] ?? 0;
    }
    failed = answer.failed.length;
  }
  return PwnedAnswers(
    byDigest: {
      for (final password in passwords)
        if ((held.answers[held.digest(password)] ?? 0) > 0) held.digest(password): held.answers[held.digest(password)]!,
    },
    failed: failed,
    digest: held.digest,
  );
});

/// Asks Pwned Passwords again about every password, and refreshes the lists when that is on, for "Check now".
Future<void> checkNow(WidgetRef ref) async {
  ref.invalidate(pwnedSessionProvider);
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

/// The open vault session's [StrengthSession]. It goes with the report that reads it, so nothing of it outlives the session.
final strengthSessionProvider = Provider.autoDispose<StrengthSession>((ref) {
  ref.watch(vaultControllerProvider.select((state) => state.session));
  final held = StrengthSession();
  ref.onDispose(held.clear);
  return held;
});

/// The findings of the open vault's logins, cards, identity documents and keys, or null while the vault is locked or the data and the
/// estimator are loading, or the first strengths are being worked out. While new passwords are estimated, the report before them.
final securityReportProvider = Provider<ReportResult?>((ref) {
  final (unlocked, logins, passkeys, accounts, cards, identities, keys) = ref.watch(
    vaultControllerProvider.select(
      (state) => (state.isUnlocked, state.logins, state.passkeys, state.accounts, state.cards, state.identities, state.keys),
    ),
  );
  final data = ref.watch(reportDataProvider);
  final strength = ref.watch(strengthDataProvider).value;
  if (!unlocked || data == null || strength == null) return null;
  if (logins.isEmpty && cards.isEmpty && identities.isEmpty && keys.isEmpty) return const ReportResult();
  // A hidden password takes no part in "reused", "weak" or "exposed": that a login shares its password with one the member can
  // read, or how strong it is, would tell what it is
  final hidden = ref.watch(hiddenPasswordsProvider);
  // The password-to-count map the engine reads is made here, for this run, and kept nowhere
  final answers = ref.watch(pwnedCountsProvider).value ?? PwnedAnswers.none;
  final pwned = {
    for (final login in logins)
      if (!hidden.hides(login) && (login.password?.isNotEmpty ?? false) && answers.countOf(login.password!) > 0)
        login.password!: answers.countOf(login.password!),
  };
  final input = reportInputFromVault(
    logins: logins,
    passkeys: passkeys,
    accounts: accounts,
    cards: cards,
    identities: identities,
    keys: keys,
    sites: SiteMatcher(suffixes: ref.watch(publicSuffixListProvider).value),
    now: ref.watch(clockProvider)().millisecondsSinceEpoch,
    oldPasswordDays: ref.watch(oldPasswordDaysProvider),
    hiddenPasswordIds: hidden.hiddenIds(logins),
    pwned: pwned,
    data: data,
    deviceIgnores: ref.watch(localHealthIgnoreProvider),
    account: ref.watch(linkAccountProvider),
  );
  // A few passwords are estimated at once; more than that in chunks with the event loop between them, so no frame waits
  final held = ref.watch(strengthSessionProvider);
  final missing = held.missing(input);
  for (final login in missing.take(strengthChunk)) {
    held.estimate(login, strength);
  }
  if (missing.length <= strengthChunk) return held.last = held.reportOf(input, strength);
  var dropped = false;
  ref.onDispose(() => dropped = true);
  final session = ref.read(vaultControllerProvider).session;
  unawaited(() async {
    for (var from = strengthChunk; from < missing.length; from += strengthChunk) {
      await Future<void>.delayed(Duration.zero);
      // Stops once the inputs changed, which starts over with what is left, or the vault locked
      if (dropped || !ref.mounted || !identical(ref.read(vaultControllerProvider).session, session)) return;
      for (final login in missing.skip(from).take(strengthChunk)) {
        held.estimate(login, strength);
      }
    }
    ref.invalidateSelf();
  }());
  return held.last;
});
