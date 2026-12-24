/// Sending the vault's items to another app on the phone as Credential Exchange (openspec: plan
/// add-credential-exchange, tasks group 8, design decision 11): what the person can pick, what
/// would be left out and why, and where the JSON goes. The sheet that asks
/// (`credential_export_sheet.dart`) shows all of it before anything is read.
///
/// Export is built but switched off, a platform at a time. [credentialExportAndroidEnabledProvider] and
/// [credentialExportIosEnabledProvider] are false until the owner has checked that platform on a phone (tasks 8.5
/// and 8.7), and while a platform's is false no row, no registration and no request is answered for it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/models/item_history.dart' show historyKey, withoutHistory;
import 'package:kemlock_core/models/trash.dart' show Trashable;
import 'package:kemlock_core/models/vault_entry.dart' show VaultEntry;

import '../../crypto/account/encoding.dart' show Owner;
import '../../models/identity.dart';
import '../../models/login.dart';
import '../../models/otp_account.dart';
import '../../models/passkey.dart';
import '../../models/payment_card.dart';
import '../../models/secure_note.dart';
import '../../models/vault_file.dart';
import '../../models/vault_key.dart';
import '../../platform/credential_exchange.dart';
import '../../vault/vault_controller.dart';
import '../import/formats/cxf_writer.dart';
import '../spaces/space_bridge.dart' show plainWebDavSpaceIds;
import '../spaces/space_policies_provider.dart';
import '../spaces/space_scope.dart' show serverSpaceUuidOrNull;
import '../sync/sync.dart' show Space;
import '../sync/sync_store.dart';

/// The build-time switches, one for each platform, because each is checked on its own phones: a release turns on
/// Android's with `--dart-define=KEMLOCK_CREDENTIAL_EXPORT_ANDROID=true` and iOS's with
/// `--dart-define=KEMLOCK_CREDENTIAL_EXPORT_IOS=true`. Both are off by default. The Android component's
/// `credential_export_enabled` resource is made from Android's define (and the old one below) by the plugin's
/// build.gradle.kts, so Dart and the manifest can't differ.
const bool credentialExportAndroidBuilt = bool.fromEnvironment('KEMLOCK_CREDENTIAL_EXPORT_ANDROID');
const bool credentialExportIosBuilt = bool.fromEnvironment('KEMLOCK_CREDENTIAL_EXPORT_IOS');

/// The first switch, `--dart-define=KEMLOCK_CREDENTIAL_EXPORT=true`, kept for builds that already pass it: it turns on
/// both platforms.
const bool credentialExportBuilt = bool.fromEnvironment('KEMLOCK_CREDENTIAL_EXPORT');

/// Whether both platforms are on, by the old switch. Tests turn it on to see the sheet; the two providers below read it.
final credentialExportEnabledProvider = Provider<bool>((ref) => credentialExportBuilt);

/// Whether Android's export is on: the hand-off from another app's import, the entries Klavidor lists, and the requests it
/// answers.
final credentialExportAndroidEnabledProvider = Provider<bool>(
  (ref) => credentialExportAndroidBuilt || ref.watch(credentialExportEnabledProvider),
);

/// Whether iOS 26's export is on: the row that opens the system's sheet of apps.
final credentialExportIosEnabledProvider = Provider<bool>((ref) => credentialExportIosBuilt || ref.watch(credentialExportEnabledProvider));

/// Whether an item stays out of every export because it is in the Trash.
final exportItemTrashedProvider = Provider<bool Function(Object item)>(
  (ref) =>
      (item) => item is Trashable && item.trashedAt != null,
);

/// The ids of the spaces whose rules forbid exporting their items (add-server-spaces, task 7.4): the
/// spaces whose verified chain has the no-export policy on (`SpacePolicies.noExport`). WebDAV spaces
/// have no rules. Whatever it names is left out of every export, and the sheet says which space, by
/// name. The other shared server spaces' items [serverSpaceItemProvider] leaves out whole.
final blockedExportSpacesProvider = Provider<Set<String>>((ref) => ref.watch(spacePoliciesProvider).noExport);

/// Whether an item with the space id it is given belongs to a shared server space, and so stays out of every
/// Credential Exchange export, whatever its policy says. The owner's decision, kept when add-server-spaces 7.4 gave
/// export a policy: a space that forbids export is named by [blockedExportSpacesProvider], and the rest of a server
/// space's items still don't leave for another app. Personal items (no space id) and the items
/// of a WebDAV space, which the vault's sync settings list and which have no rules, go as before. Any other id
/// is a server space's, including one the settings can't be read for (a locked vault, settings still loading),
/// so a gap in what is known leaves an item out and never sends it.
///
/// A WebDAV space that moved keeps its WebDAV id on the phone (`plainWebDavSpaceIds` leaves it out), so its items are a server
/// space's here. When the export policy reads the space's chain, it looks it up under `serverSpaceUuid(spaceId)`, which is how
/// a moved space's chain is reported, so a moved space's items stay out while the chain forbids export.
final serverSpaceItemProvider = Provider<bool Function(String spaceId)>((ref) {
  final settings = ref.watch(syncProvider.select((sync) => sync.settings));
  final webDav = plainWebDavSpaceIds(settings?.spaces ?? const <Space>[]);
  return (spaceId) => spaceId.isNotEmpty && !webDav.contains(spaceId);
});

/// The kinds of item the person picks among. Backup codes, contacts, File items and security-key accounts have
/// no Credential Exchange type and are never offered (they are listed as left out).
enum ExportKind {
  logins('basic-auth'),
  codes('totp'),
  passkeys('passkey'),
  notes('note'),
  cards('credit-card'),
  identities('person-name'),
  keys('ssh-key');

  const ExportKind(this.main);

  /// The Credential Exchange credential type this kind is made of: what an importer must have asked for to be
  /// offered the kind. An identity's is its `person-name`; its address and documents ride along only if they were
  /// asked for as well ([writeCxf]'s `asked`).
  final String main;

  /// Whether a request for [asked] types wants this kind: it asked for the kind's [main] type. A null request wants
  /// anything. Asking for a type the kind only also contains, such as `totp`, which a login carries, is not asking for
  /// the kind.
  bool askedFor(Set<String>? asked) => asked == null || asked.contains(main);
}

/// What the vault holds that has no Credential Exchange type, by how it is told to the person.
enum ExportNotCarried { backupServices, contacts, onKey, files, attachments }

/// What an export of the open vault could hold, and what it could not.
class CredentialExportPlan {
  CredentialExportPlan._({
    required this.all,
    required this.counts,
    required this.blocked,
    required this.serverSpaceItems,
    required this.notCarried,
    required this.asked,
  });

  /// Every item that may leave: the vault's, less what a space forbids.
  final CxfExportItems all;

  /// How many items of each kind may leave.
  final Map<ExportKind, int> counts;

  /// The name of each space whose rules forbid export, with how many of its items were left out.
  final Map<String, int> blocked;

  /// How many items of shared server spaces were left out, whatever their kind.
  final int serverSpaceItems;

  /// What no Credential Exchange type carries, by kind, with its count.
  final Map<ExportNotCarried, int> notCarried;

  /// The credential types the receiving app asked for; null when it asked for any. The counts below are the writer's own for
  /// them.
  final Set<String>? asked;

  /// What the writer makes of each set of kinds, found once: building it is the writer's whole work minus the JSON.
  final _written = <String, ({int items, List<CxfLeftOut> leftOut})>{};

  ({int items, List<CxfLeftOut> leftOut}) _writerOn(Set<ExportKind> kinds) =>
      _written.putIfAbsent((kinds.map((kind) => kind.index).toList()..sort()).join(','), () => cxfPlan(pick(kinds), asked: asked));

  /// [all] cut to the [kinds] picked.
  CxfExportItems pick(Set<ExportKind> kinds) => CxfExportItems(
    owner: all.owner,
    logins: kinds.contains(ExportKind.logins) ? all.logins : const [],
    codes: kinds.contains(ExportKind.codes) ? all.codes : const [],
    passkeys: kinds.contains(ExportKind.passkeys) ? all.passkeys : const [],
    notes: kinds.contains(ExportKind.notes) ? all.notes : const [],
    cards: kinds.contains(ExportKind.cards) ? all.cards : const [],
    identities: kinds.contains(ExportKind.identities) ? all.identities : const [],
    keys: kinds.contains(ExportKind.keys) ? all.keys : const [],
  );

  /// How many items of [kind] the writer writes when it is the only kind: the writer's own rules, which leave out the
  /// codes, passkeys and keys it can't carry, and any item with nothing left that the receiving app asked for.
  int sendable(ExportKind kind) => _writerOn({kind}).items;

  /// How many items go for [kinds], by the writer's own count: a code that goes inside its login's item is not one more.
  int sending(Set<ExportKind> kinds) => kinds.isEmpty ? 0 : _writerOn(kinds).items;

  /// What the writer would leave out of [kinds], by reason, with each count.
  Map<CxfLeftOutReason, int> leftOut(Set<ExportKind> kinds) {
    final counts = <CxfLeftOutReason, int>{};
    for (final item in kinds.isEmpty ? const <CxfLeftOut>[] : _writerOn(kinds).leftOut) {
      counts[item.reason] = (counts[item.reason] ?? 0) + 1;
    }
    return counts;
  }
}

/// Plans an export of [vault]. An item for which [inServerSpace] says it is in a shared server space stays out, and
/// the plan counts it ([CredentialExportPlan.serverSpaceItems]); the function has no default, so a caller can't forget
/// it. An item of a space in [blockedSpaces] stays out, and the plan counts it under the space's name ([spaceName]). A
/// login for which [hidesPassword] says a space hides its password from the member stays out too, uncounted, as does a passkey for
/// which [hidesKey] says its private key may not be given to the member. This reads each item's kind and space, never a secret. An
/// item in the Trash ([Trashable.trashedAt]) stays out without being counted, whatever [isTrashed] says; [isTrashed] can only
/// add to that. An item that leaves holds no version history ([withoutHistory]): the old versions hold the secrets it had
/// before. [asked] is what the receiving app asked for, which the counts follow. [owner] is the Klavidor Server account's user
/// owner, by which a code is found for a login with an old id.
CredentialExportPlan planCredentialExport(
  VaultState vault, {
  required bool Function(String spaceId) inServerSpace,
  Set<String> blockedSpaces = const {},
  String? Function(String spaceId)? spaceName,
  bool Function(Login login)? hidesPassword,
  bool Function(Passkey passkey)? hidesKey,
  bool Function(Object item)? isTrashed,
  Set<String>? asked,
  Owner? owner,
}) {
  final blocked = <String, int>{};
  var serverSpaceItems = 0;
  List<T> allowed<T>(List<T> items, String? Function(T item) spaceOf) {
    final kept = <T>[];
    for (final item in items) {
      if ((item is Trashable && item.trashedAt != null) || (isTrashed?.call(item as Object) ?? false)) {
        continue;
      }
      final space = spaceOf(item);
      // A space that forbids export comes first, so the sheet names it; the rest of a server space's items are counted
      // A moved WebDAV space keeps its WebDAV id here, and its chain is reported under its server UUID, so both are looked up
      if (space != null && (blockedSpaces.contains(space) || blockedSpaces.contains(serverSpaceUuidOrNull(space)))) {
        final name = spaceName?.call(space) ?? space;
        blocked[name] = (blocked[name] ?? 0) + 1;
      } else if (space != null && inServerSpace(space)) {
        serverSpaceItems++;
      } else {
        kept.add(item);
      }
    }
    return kept;
  }

  final all = CxfExportItems(
    owner: owner,
    // A login whose password a space hides from the member never leaves, or the other app would hold the password. The
    // space checks come first, so a server space's login, hidden until its chain reports, is still counted as left out
    logins: [
      for (final login in allowed<Login>(vault.logins, (item) => item.spaceId))
        if (!(hidesPassword?.call(login) ?? false)) _bare(login, login.extra),
    ],
    codes: allowed<OtpAccount>(vault.accounts, (item) => item.spaceId),
    passkeys: [
      for (final passkey in allowed<Passkey>(vault.passkeys, (item) => item.spaceId))
        if (!(hidesKey?.call(passkey) ?? false)) passkey,
    ],
    notes: [for (final note in allowed<SecureNote>(vault.notes, (item) => item.spaceId)) _bare(note, note.extra)],
    cards: [for (final card in allowed<PaymentCard>(vault.cards, (item) => item.spaceId)) _bare(card, card.extra)],
    identities: [for (final identity in allowed<Identity>(vault.identities, (item) => item.spaceId)) _bare(identity, identity.extra)],
    keys: allowed<VaultKey>(vault.keys, (item) => item.spaceId),
  );
  return CredentialExportPlan._(
    all: all,
    counts: {
      ExportKind.logins: all.logins.length,
      ExportKind.codes: all.codes.length,
      ExportKind.passkeys: all.passkeys.length,
      ExportKind.notes: all.notes.length,
      ExportKind.cards: all.cards.length,
      ExportKind.identities: all.identities.length,
      ExportKind.keys: all.keys.length,
    },
    blocked: blocked,
    serverSpaceItems: serverSpaceItems,
    notCarried: {
      ExportNotCarried.backupServices: vault.backupServices.length,
      ExportNotCarried.contacts: vault.contacts.length,
      ExportNotCarried.onKey: vault.keyAccounts.length,
      ExportNotCarried.files: allowed<VaultFile>(vault.files, (item) => item.spaceId).length,
      // A note goes without the files attached to it: counted once per note
      ExportNotCarried.attachments: all.notes.where((note) => note.files.isNotEmpty).length,
    },
    asked: asked,
  );
}

/// [item] without its version history, which sits among the keys the model doesn't know ([extra]); the same item when it has none.
T _bare<T extends VaultEntry<T>>(T item, Map<String, Object?> extra) => extra.containsKey(historyKey) ? withoutHistory(item) : item;

/// The person closed the system's list of apps without choosing one, or the other app gave up.
class CredentialExportCancelled implements Exception {
  const CredentialExportCancelled();

  @override
  String toString() => 'CredentialExportCancelled';
}

/// The hand-off failed. It carries nothing of what was sent. [writeFailed] says the other app was reached and asked for the
/// items, but could not be given them, so the sheet can tell that from a request that was gone.
class CredentialExportFailed implements Exception {
  const CredentialExportFailed({this.writeFailed = false});

  final bool writeFailed;

  @override
  String toString() => 'CredentialExportFailed';
}

/// What the sheet warns about the app that will receive the items, beyond its name and package.
enum ExportWarning {
  /// It was not installed from an app store and is not part of the phone.
  source,

  /// It is not set up on the phone as a credential or autofill service, as an app that takes a password manager's export
  /// usually is.
  provider,
}

/// Where an export's JSON goes, and who asked for it.
abstract interface class CredentialExportTarget {
  /// The receiving app, when it is known before anything is sent (an Android request names it); null on
  /// iOS, where the person picks it in the system's sheet after Klavidor has handed over.
  String? get appName;

  /// The receiving app's package name, shown under its name because a label proves nothing; null when the app is
  /// not known before anything is sent (iOS).
  String? get appPackage;

  /// The credential types the receiving app asked for; null when it asked for any.
  Set<String>? get askedTypes;

  /// What is odd about the receiving app, which the sheet says before the person sends: empty for iOS, where the system
  /// names no app until the data is handed over.
  Set<ExportWarning> get warnings;

  /// The vault the receiving app was sent to, when it named one; null for any.
  String? get vaultId;

  /// Hands CXF JSON to the receiving app, made by [json] when the target is ready for it: at once on Android, and on
  /// iOS only after the system's sheet has been gone on, so that the plaintext doesn't wait in memory while the person
  /// chooses. [json] is called at most once and not at all if the person closes the sheet; what it throws ends the send.
  /// Throws [CredentialExportCancelled] or [CredentialExportFailed]. The string is dropped at once after.
  Future<void> send(Future<String> Function() json);

  /// Tells the receiving app nothing is coming. Safe to call more than once, and after [send].
  Future<void> cancel();

  /// Whether the receiving app can still be answered. False once its request ended without Klavidor's say (the app's screen
  /// closed, its task went away, or a newer request replaced it) and once [send] or [cancel] has run; the payload is not
  /// built for a target that is not open. Always true on iOS, where the system's sheet is the one to say.
  bool get isOpen;

  /// Fires when the receiving app's request ends on its own, which closes the sheet that holds it. Never on iOS.
  Stream<void> get closed;
}

/// iOS 26: the system asks which app, and takes the JSON (`ASCredentialExportManager`).
class IosExportTarget implements CredentialExportTarget {
  const IosExportTarget(this._exchange);

  final IosCredentialExchange _exchange;

  @override
  String? get appName => null;

  @override
  String? get appPackage => null;

  @override
  Set<String>? get askedTypes => null;

  @override
  Set<ExportWarning> get warnings => const {};

  @override
  String? get vaultId => null;

  @override
  bool get isOpen => true;

  @override
  Stream<void> get closed => const Stream.empty();

  @override
  Future<void> send(Future<String> Function() json) async {
    try {
      await _exchange.export(json);
    } on IosExportCancelled {
      throw const CredentialExportCancelled();
    } on IosExchangeFailed {
      throw const CredentialExportFailed();
    }
  }

  @override
  Future<void> cancel() async {}
}

/// Which row the export sheet shows for sending to another app.
enum ExportRow {
  /// Nothing: export is off, or this phone can't take part.
  none,

  /// iOS 26 and later: a button that opens the system's sheet of apps.
  iosStart,

  /// Android, store build: the transfer starts in the other app.
  androidSteps,
}

/// Which row applies: none while the switch of the platform it would be for is off.
final exportRowProvider = FutureProvider<ExportRow>((ref) async {
  final ios = ref.watch(credentialExportIosEnabledProvider);
  final android = ref.watch(credentialExportAndroidEnabledProvider);
  if (!ios && !android) {
    return ExportRow.none;
  }
  // Each platform is asked only if its own switch is on
  if (ios && await ref.read(iosCredentialExchangeProvider).supported()) {
    return ExportRow.iosStart;
  }
  return android && await ref.read(credentialTransferProvider).isAvailable() ? ExportRow.androidSteps : ExportRow.none;
});
