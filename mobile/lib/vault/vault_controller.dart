import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/features/contacts/contact_key_info.dart' show contactKeyInfo;
import 'package:kemlock_core/features/import/import_merge.dart' show addingImported;
import 'package:kemlock_core/models/item_history.dart' show ItemVersion, restoreVersion, versionsOf, withVersions, withoutHistory;
import 'package:kemlock_core/models/item_link.dart';
import 'package:kemlock_core/models/report_settings.dart';
import 'package:kemlock_core/models/trash.dart';
import 'package:kemlock_core/vault/item_links.dart';
import 'package:kemlock_core/vault/trash.dart';

import '../core/ids.dart';
import '../core/providers.dart';
import '../core/public_suffixes.dart';
import '../core/storage/key_value_store.dart';
import '../core/toasts.dart';
import '../crypto/account/encoding.dart' show Owner, uuidBytes;
import '../crypto/p256.dart';
import '../features/backup/backup_codes.dart';
import '../features/contacts/contact_keys.dart' show withCheckedAddresses;
import '../features/duplicates/dedup_store.dart' show DedupStore;
import '../features/duplicates/duplicate_merge.dart';
import '../features/duplicates/duplicate_rules.dart' show contactTagInput;
import '../features/duplicates/follow_ids.dart';
import '../features/keys/key_bridge.dart' show combinedPgpKey, grownPgpKey, keyIdentity;
import '../features/keys/key_reminders.dart';
import '../features/links/link_account.dart';
import '../features/lock/unlock_attempts.dart';
import '../features/logins/login_inbox.dart';
import '../features/logins/login_sites.dart';
import '../features/security/security_local.dart' show localHealthIgnoreProvider;
import '../features/spaces/hidden_passwords.dart';
import '../features/spaces/km_server_spaces.dart' show kmSpaceCacheKey;
import '../features/spaces/space_scope.dart' show serverSpaceUuidOrNull;
import '../features/sync/kemlock/km_cache.dart';
import '../features/sync/kemlock/km_files.dart' show KmFiles, kmServerFileId, kmUnnamedFile;
import '../features/sync/kemlock/km_kinds.dart' show kmItemId;
import '../features/sync/kemlock/km_move.dart' show kmRefusedIds;
import '../features/sync/kemlock/km_session.dart' show keyKemlockCache;
import '../features/sync/kemlock/km_trust.dart' show kmTrustTag, kmTrustTags;
import '../features/sync/kemlock_flow.dart' show kmDeviceKeyTag;
import '../features/sync/kemlock_host_factory.dart' show VaultKmFiles;
import '../features/sync/sync.dart' show Space;
import '../features/sync/sync_merge.dart';
import '../features/sync/sync_store.dart';
import '../features/vault/last_used.dart' show lastUsedProvider;
import '../i18n/messages.dart';
import '../models/backup_service.dart';
import '../models/contact.dart';
import '../models/custom_field.dart';
import '../models/generated_password.dart';
import '../models/identity.dart';
import '../models/json.dart';
import '../models/key_account.dart';
import '../models/login.dart';
import '../models/otp_account.dart';
import '../models/passkey.dart';
import '../models/payment_card.dart';
import '../models/secure_note.dart';
import '../models/vault_entry.dart';
import '../models/vault_file.dart';
import '../models/vault_key.dart';
import '../models/website_rule.dart';
import '../platform/autofill.dart';
import '../platform/credential_exchange.dart';
import '../platform/device_keys.dart';
import '../platform/push.dart';
import '../platform/secret_clipboard.dart';
import '../platform/shared_items.dart';
import '../platform/unlock_keys.dart';
import '../security_key/oath/oath_name.dart';
import 'attachment_store.dart';
import 'edit_rebase.dart';
import 'lock_safe_vault_store.dart';
import 'new_ids.dart';
import 'pending_deletions.dart';
import 'report_settings_store.dart';
import 'vault_deletion.dart';
import 'vault_providers.dart';
import 'vault_registry.dart';
import 'vault_store.dart';

/// The id of the report settings item: the account's, when the vault syncs to a Klavidor Server account ([accountId]), else the
/// vault's own ([vaultId]).
String reportSettingsIdFor(String? accountId, String vaultId) =>
    accountId != null ? settingsItemId(accountId) : localSettingsItemId(vaultId);

/// Where the app is: no vault yet, a locked vault, or an open one.
enum VaultPhase { setup, locked, unlocked }

/// The live items of [all], as one list that is the same object for the same [all]: [all] itself while nothing in it is in the
/// Trash, so a screen that watches a list isn't rebuilt by a change of another.
List<T> _live<T extends Trashable<T>>(List<T> all) {
  final held = _liveLists[all];
  if (held != null) return held as List<T>;
  final live = liveItems(all);
  final result = live.length == all.length ? all : live;
  _liveLists[all] = result;
  return result;
}

final _liveLists = Expando<List<Object?>>('live items');

/// The open vault's id, name and whether the lock screen lists it.
@immutable
class VaultInfo {
  const VaultInfo({required this.id, this.name, this.hidden = false});

  final String id;

  /// Null for the first vault until it's named.
  final String? name;

  /// Not offered on the lock screen.
  final bool hidden;

  @override
  bool operator ==(Object other) => other is VaultInfo && other.id == id && other.name == name && other.hidden == hidden;

  @override
  int get hashCode => Object.hash(id, name, hidden);
}

/// The vault and, while it's open, its keys and contents.
@immutable
class VaultState {
  /// The lists [accounts], [notes], [passkeys], [keys], [logins], [cards], [identities] and [files] are every item of the kind,
  /// those in the Trash too: they are what is saved and synced. What the screens read from the state of the same names (`logins`,
  /// `cards`, ...) is the live items alone, see [allLogins] and the Trash ([trash]).
  const VaultState({
    required this.phase,
    this.session,
    List<OtpAccount> accounts = const [],
    List<BackupService> backupServices = const [],
    List<SecureNote> notes = const [],
    List<Passkey> passkeys = const [],
    List<VaultKey> keys = const [],
    List<KeyAccount> keyAccounts = const [],
    List<Contact> contacts = const [],
    List<Login> logins = const [],
    List<PaymentCard> cards = const [],
    List<Identity> identities = const [],
    List<VaultFile> files = const [],
    this.reportSettings = const [],
    this.generated = const [],
    required this.vault,
    this.revision = 0,
    this.offerBiometric = false,
    this.replacingKey = false,
    this.keyExposed = false,
    this.offerKeyReplacement = false,
  }) : allAccounts = accounts,
       allBackupServices = backupServices,
       allKeyAccounts = keyAccounts,
       allContacts = contacts,
       allNotes = notes,
       allPasskeys = passkeys,
       allKeys = keys,
       allLogins = logins,
       allCards = cards,
       allIdentities = identities,
       allFiles = files;

  final VaultPhase phase;

  /// The open vault's keys; null unless [phase] is unlocked.
  final VaultSession? session;

  /// Every code account, those in the Trash too.
  final List<OtpAccount> allAccounts;

  /// Every service with backup codes, those in the Trash too.
  final List<BackupService> allBackupServices;

  /// Every note, those in the Trash too.
  final List<SecureNote> allNotes;

  /// Every passkey, those in the Trash too.
  final List<Passkey> allPasskeys;

  /// Every key, those in the Trash too.
  final List<VaultKey> allKeys;

  /// What the vault remembers of the accounts on security keys: names,
  /// never secrets or codes (openspec: add-security-key-codes).
  final List<KeyAccount> allKeyAccounts;

  /// Other people's public keys, those in the Trash too.
  final List<Contact> allContacts;

  /// Every login (openspec: add-passwords), those in the Trash too.
  final List<Login> allLogins;

  /// Every card, those in the Trash too.
  final List<PaymentCard> allCards;

  /// Every identity, those in the Trash too.
  final List<Identity> allIdentities;

  /// Every File item, each holding one attached file, those in the Trash too.
  final List<VaultFile> allFiles;

  // What the screens read: the live items, the same list object as the one held while nothing is in the Trash.

  /// The vault's code accounts outside the Trash.
  List<OtpAccount> get accounts => _live(allAccounts);

  /// The vault's services with backup codes outside the Trash.
  List<BackupService> get backupServices => _live(allBackupServices);

  /// What the vault remembers of the accounts on security keys, outside the Trash.
  List<KeyAccount> get keyAccounts => _live(allKeyAccounts);

  /// Other people's public keys, outside the Trash.
  List<Contact> get contacts => _live(allContacts);

  /// The vault's notes outside the Trash.
  List<SecureNote> get notes => _live(allNotes);

  /// The vault's passkeys outside the Trash.
  List<Passkey> get passkeys => _live(allPasskeys);

  /// The vault's keys outside the Trash.
  List<VaultKey> get keys => _live(allKeys);

  /// The vault's logins outside the Trash (openspec: add-passwords).
  List<Login> get logins => _live(allLogins);

  /// The vault's cards outside the Trash.
  List<PaymentCard> get cards => _live(allCards);

  /// The vault's identities outside the Trash.
  List<Identity> get identities => _live(allIdentities);

  /// The vault's File items outside the Trash.
  List<VaultFile> get files => _live(allFiles);

  /// The items in the Trash, and what can be done to them (`trash.dart` of Klavidor-core).
  TrashLists get trash => TrashLists(
    logins: allLogins,
    cards: allCards,
    identities: allIdentities,
    notes: allNotes,
    keys: allKeys,
    passkeys: allPasskeys,
    files: allFiles,
    accounts: allAccounts,
    backupServices: allBackupServices,
    contacts: allContacts,
    keyAccounts: allKeyAccounts,
  );

  /// How many items are in the Trash, the lists of backup codes and contacts the Trash page lists beside core's included.
  int get trashCount {
    final codes = allBackupServices.where((service) => service.isTrashed).length;
    return trash.count + codes + allContacts.where((contact) => contact.isTrashed).length;
  }

  /// The account's report settings (docs/security-reports.md, section 7): none until the person changes one.
  final List<ReportSettings> reportSettings;

  /// The passwords AutoFill generated that no saved login holds, newest last.
  final List<GeneratedPassword> generated;
  final VaultInfo vault;

  /// Counts the user's changes since unlock; sync runs once they settle and
  /// drops a result that raced one.
  final int revision;

  /// Biometric unlock can be set up for the vault just opened, so the shell offers it.
  final bool offerBiometric;

  /// The open vault's key pair is being replaced: sync stops until it ends
  /// (openspec: replace-vault-key-pair, decision 6).
  final bool replacingKey;

  /// A copy of the open vault's private key is known to have been in the
  /// app's storage beside what opens it, so old phone backups hold it, until
  /// the key pair is replaced (openspec: replace-vault-key-pair, decision 8).
  final bool keyExposed;

  /// The vault just opened is exposed and was never offered a new key pair,
  /// so the shell offers it, once.
  final bool offerKeyReplacement;

  bool get isUnlocked => phase == VaultPhase.unlocked && session != null;

  /// Every entry, those in the Trash too: what sync, links and moves between spaces work on.
  Lists get lists => Lists(
    accounts: allAccounts,
    backupServices: allBackupServices,
    keys: allKeys,
    notes: allNotes,
    passkeys: allPasskeys,
    keyAccounts: allKeyAccounts,
    contacts: allContacts,
    logins: allLogins,
    cards: allCards,
    identities: allIdentities,
    files: allFiles,
    settings: reportSettings,
  );

  /// The entries outside the Trash: what a screen that lists, counts or offers entries works on.
  Lists get liveLists => Lists(
    accounts: accounts,
    backupServices: backupServices,
    keys: keys,
    notes: notes,
    passkeys: passkeys,
    keyAccounts: keyAccounts,
    contacts: contacts,
    logins: logins,
    cards: cards,
    identities: identities,
    files: files,
    settings: reportSettings,
  );

  VaultState copyWith({
    VaultPhase? phase,
    VaultSession? session,
    bool clearSession = false,
    List<OtpAccount>? accounts,
    List<BackupService>? backupServices,
    List<SecureNote>? notes,
    List<Passkey>? passkeys,
    List<VaultKey>? keys,
    List<KeyAccount>? keyAccounts,
    List<Contact>? contacts,
    List<Login>? logins,
    List<PaymentCard>? cards,
    List<Identity>? identities,
    List<VaultFile>? files,
    List<ReportSettings>? reportSettings,
    List<GeneratedPassword>? generated,
    VaultInfo? vault,
    int? revision,
    bool? offerBiometric,
    bool? replacingKey,
    bool? keyExposed,
    bool? offerKeyReplacement,
  }) => VaultState(
    phase: phase ?? this.phase,
    session: clearSession ? null : session ?? this.session,
    accounts: accounts ?? allAccounts,
    backupServices: backupServices ?? allBackupServices,
    notes: notes ?? allNotes,
    passkeys: passkeys ?? allPasskeys,
    keys: keys ?? allKeys,
    keyAccounts: keyAccounts ?? allKeyAccounts,
    contacts: contacts ?? allContacts,
    logins: logins ?? allLogins,
    cards: cards ?? allCards,
    identities: identities ?? allIdentities,
    files: files ?? allFiles,
    reportSettings: reportSettings ?? this.reportSettings,
    generated: generated ?? this.generated,
    vault: vault ?? this.vault,
    revision: revision ?? this.revision,
    offerBiometric: offerBiometric ?? this.offerBiometric,
    replacingKey: replacingKey ?? this.replacingKey,
    keyExposed: keyExposed ?? this.keyExposed,
    offerKeyReplacement: offerKeyReplacement ?? this.offerKeyReplacement,
  );
}

final vaultControllerProvider = NotifierProvider<VaultController, VaultState>(VaultController.new);

/// The change of ids under way, sealed in the vault: the lists are saved one after another, so one stopped between two (the app
/// killed, a write that failed) is finished from this, when the vault next opens or before the next change.
const keyPendingRenames = 'backmycodes_pending_renames';

/// What a change of ids does: the new id of each old one, the space each entry renamed was in ('' for none), and the entries
/// that may not be written, whose links keep the old id.
typedef _Renaming = ({Map<String, String> ids, Map<String, String> spaces, Set<String> closed});

_Renaming? _renamingOf(Object? stored) => switch (stored) {
  {'ids': final Map<String, Object?> ids, 'spaces': final Map<String, Object?> spaces, 'closed': final List<Object?> closed} => (
    ids: ids.cast<String, String>(),
    spaces: spaces.cast<String, String>(),
    closed: closed.cast<String>().toSet(),
  ),
  _ => null,
};

/// Two entries are the same account when issuer and secret match.
String _accountKey(OtpAccount a) => '${a.issuer}::${a.secret}';

String _displayName(OtpAccount a) => (a.name?.trim().isNotEmpty ?? false)
    ? a.name!.trim()
    : a.issuer.isNotEmpty
    ? a.issuer
    : a.label;

/// The vault's state machine and every change to its contents, as `App.tsx`
/// kept them: open, lock and switch vaults; add, edit, reorder and remove
/// accounts with an undo; backup services and their codes; imports; and
/// what sync merged. Each entry the user adds or edits is stamped, so sync
/// can tell which copy is newer. A failed save puts the lists back and says so.
class VaultController extends Notifier<VaultState> {
  @override
  VaultState build() {
    final store = ref.read(vaultStoreProvider);
    final setUp = store.isVaultSetup();
    // UserDefaults goes with an uninstall and the Keychain doesn't: a start with no vault leaves
    // no biometric unlock key or hardware device key from an earlier install behind
    if (!setUp && defaultTargetPlatform == TargetPlatform.iOS) {
      unawaited(ref.read(unlockKeysProvider).deleteAll().catchError((Object _) {}));
      unawaited(ref.read(deviceKeysProvider).deleteAll().catchError((Object _) {}));
    }
    // Key reminders follow the keys, the cards and the identity documents: scheduled again whenever a vault opens and whenever
    // they change, by hand, by an import or by sync, since nothing can be read once it is locked
    // (openspec: add-key-expiry-warnings). Locking leaves them as they are.
    listenSelf((previous, next) {
      if (!next.isUnlocked) return;
      final same =
          previous != null &&
          previous.isUnlocked &&
          identical(previous.allKeys, next.allKeys) &&
          identical(previous.allCards, next.allCards) &&
          identical(previous.allIdentities, next.allIdentities) &&
          previous.vault == next.vault;
      if (!same) unawaited(ref.read(keyRemindersProvider).syncOpenVault());
    });
    return VaultState(phase: setUp ? VaultPhase.locked : VaultPhase.setup, vault: _describe());
  }

  VaultStore get _store => ref.read(vaultStoreProvider);
  VaultRegistry get _vaults => ref.read(vaultRegistryProvider);
  String _t(String id, [Map<String, Object?> args = const {}]) => ref.read(messagesProvider).t(id, args);
  int get _now => ref.read(clockProvider)().millisecondsSinceEpoch;

  void _toast(String id, [Map<String, Object?> args = const {}, ToastSeverity severity = ToastSeverity.success]) =>
      ref.read(toastsProvider.notifier).show(_t(id, args), severity: severity);

  VaultInfo _describe() {
    final vaults = ref.read(vaultRegistryProvider);
    final id = vaults.active;
    return VaultInfo(id: id, name: vaults.vaultName(id), hidden: !vaults.isListed(id));
  }

  /// kemlock-core's `stampChanged`, looking only at the entries of [next] that aren't the very ones [previous] holds: comparing
  /// every entry of a large vault on each change held up the screen.
  List<T> _stamp<T extends VaultEntry<T>>(List<T> next, List<T> previous, {int? at}) {
    final held = {for (final entry in previous) entry.id: entry};
    final others = [
      for (final entry in next)
        if (!identical(entry, held[entry.id])) entry,
    ];
    final stamped = stampChanged(others, [for (final entry in others) ?held[entry.id]], now: at ?? _now).iterator;
    return [for (final entry in next) identical(entry, held[entry.id]) ? entry : (stamped..moveNext()).current];
  }

  List<OtpAccount> _touchAccounts(List<OtpAccount> next) => _stamp(next, state.allAccounts);
  List<BackupService> _touchServices(List<BackupService> next) => _stamp(next, state.allBackupServices);

  /// Opens the vault after setup or unlock: loads its accounts and services.
  /// When the lock screen had [failures], wrong passwords typed since its
  /// vault, or with [phoneSlot] any vault, last opened, says so once.
  Future<void> open(VaultSession session, {UnlockFailures failures = UnlockFailures.none, bool phoneSlot = false}) async {
    _vaults.rememberVault(_vaults.active);
    final vault = _describe();
    final Object? unfinished;
    try {
      final accounts = await _store.loadAccounts(session);
      final services = await _store.loadBackupServices(session);
      final notes = await _store.loadNotes(session);
      final passkeys = await _store.loadPasskeys(session);
      final keys = await _store.loadKeys(session);
      final keyAccounts = await _store.loadKeyAccounts(session);
      final storedContacts = await _store.loadContacts(session);
      // A check made before checks kept their addresses covers those of the key as it is now, read
      // this once and written down; a save that fails is tried again the next time
      final contacts = [for (final contact in storedContacts) withCheckedAddresses(contact)];
      if (contacts.indexed.any((c) => !identical(c.$2, storedContacts[c.$1]))) {
        await _store.saveContacts(contacts, session).then<void>((_) {}, onError: (Object _) {});
      }
      final logins = await _store.loadLogins(session);
      final cards = await _store.loadCards(session);
      final identities = await _store.loadIdentities(session);
      final files = await _store.loadFiles(session);
      // A change of ids that was stopped before it reached every list, finished once the vault is open
      unfinished = await _store.loadEncryptedValue(keyPendingRenames, session).then<Object?>((value) => value, onError: (Object _) => null);
      // A vault written before the settings item has none: the defaults stand until a setting changes
      final reportSettings = await _store
          .loadSettings(session)
          .then<List<ReportSettings>>((list) => list, onError: (Object _) => const <ReportSettings>[]);
      // Generated passwords are kept a month, and until a login holds them, usernames three; the others go as the vault opens
      final stored = await _store
          .loadGenerated(session)
          .then<List<GeneratedPassword>>((list) => list, onError: (Object _) => const <GeneratedPassword>[]);
      final held = {for (final login in logins) ?login.password};
      // A username is kept 90 days and whatever a login's password is; a password 30 days and until a login holds it
      final generated = keptGenerated(stored, nowMs: _now, heldPasswords: held);
      if (generated.length != stored.length) unawaited(_store.saveGenerated(generated, session).catchError((Object _) {}));
      // What is known about its key pair; a value that won't open doesn't keep the vault shut
      final keyInfo = await _store.loadKeyInfo(session).then<KeyInfo?>((info) => info, onError: (Object _) => null);
      state = VaultState(
        phase: VaultPhase.unlocked,
        session: session,
        accounts: accounts,
        backupServices: services,
        notes: notes,
        passkeys: passkeys,
        keys: keys,
        keyAccounts: keyAccounts,
        contacts: contacts,
        logins: logins,
        cards: cards,
        identities: identities,
        files: files,
        reportSettings: reportSettings,
        generated: generated,
        vault: vault,
        keyExposed: keyInfo?.exposed ?? false,
        offerKeyReplacement: (keyInfo?.exposed ?? false) && !keyInfo!.asked,
      );
    } catch (_) {
      _wipeSession(session);
      state = VaultState(phase: VaultPhase.locked, vault: vault);
      _toast('app.snack.unlockFailed', const {}, ToastSeverity.error);
      return;
    }
    if (unfinished != null) await _renamingInTurn(() => _finishRenames(unfinished, session));
    unawaited(sweepAttachments());
    // The Trash is purged by the sync host after the first sync, or at once for a vault that syncs nowhere (see purgeTrash)
    if (failures.count > 0) {
      final args = failuresArgs(failures, now: ref.read(clockProvider)(), locale: ref.read(localeProvider).locale.toLanguageTag());
      _toast(phoneSlot ? 'vault.failures.reportPhone' : 'vault.failures.report', args, ToastSeverity.info);
    }
    // Offer biometric setup when the phone has biometrics the hardware key can use (Class 3 on
    // Android) and none is set up yet. A hidden vault opens by password only, as the lock screen
    // offers quick unlock for listed ones only. Nor is it offered for a vault that needs a security
    // key, which it would open without the key (openspec: add-security-key-unlock, decision 11).
    if (!_store.hasBiometricUnlock() && !vault.hidden && !_store.unlockMode().needsKey) {
      final available = await ref.read(unlockKeysProvider).status();
      if (available && state.isUnlocked && state.session == session) state = state.copyWith(offerBiometric: true);
    }
  }

  /// The open vault's passkey inbox key, made when [create] and there is
  /// none yet; null without one, or with the vault locked.
  Future<P256KeyPair?> passkeyInbox({bool create = false}) async {
    final session = state.session;
    if (session == null) return null;
    final stored = await _store.loadPasskeyInboxKey(session);
    if (stored != null) return P256KeyPair.fromPkcs8(stored);
    if (!create) return null;
    final pair = newP256KeyPair();
    await _store.savePasskeyInboxKey(pair.toPkcs8(), session);
    return pair;
  }

  /// The inbox key a replacement of the vault's key pair left behind, under
  /// which passkeys made before it may still wait; null without one
  /// (openspec: replace-vault-key-pair, decision 7).
  Future<P256KeyPair?> previousPasskeyInbox() async {
    final session = state.session;
    if (session == null) return null;
    final stored = await _store.loadPreviousPasskeyInboxKey(session);
    return stored == null ? null : P256KeyPair.fromPkcs8(stored);
  }

  /// Forgets the inbox key a replacement left behind, once no passkey waits under it.
  Future<void> dropPreviousPasskeyInbox() async {
    final session = state.session;
    if (session != null) await _store.dropPreviousPasskeyInboxKey(session);
  }

  /// How long a stored file no note names is kept, so Undo and a note
  /// being written can still use it.
  static const unreferencedFileLife = Duration(days: 1);

  /// Deletes the open vault's stored files that no note names and that are
  /// older than [unreferencedFileLife]: removed attachments, deleted notes
  /// and files attached to a note that was never saved. A file that an item a
  /// merge took still names stays while that merge can be undone, and nothing
  /// is deleted when the merge records can't be read. Runs at unlock.
  Future<void> sweepAttachments() async {
    final session = state.session;
    if (session == null) return;
    final vaultId = state.vault.id;
    final Set<String> undoable;
    try {
      undoable = await _mergeUndoFiles(session);
    } catch (_) {
      return; // What Undo needs can't be told: nothing goes this time
    }
    if (state.session != session) return;
    final named = {
      for (final note in state.allNotes)
        for (final file in note.files) file.id,
      for (final item in state.allFiles) item.file.id,
      ...undoable,
    };
    final cutoff = ref.read(clockProvider)().subtract(unreferencedFileLife);
    final store = ref.read(attachmentStoreProvider);
    try {
      for (final file in await store.list(vaultId)) {
        // The vault may have locked or changed meanwhile
        if (state.session != session) return;
        if (!named.contains(file.id) && file.modified.isBefore(cutoff)) await store.delete(vaultId, file.id);
      }
    } catch (_) {
      // Left for the next unlock
    }
  }

  /// The ids of the stored files that the items of the merges still undoable name, the ones taken and the one kept, as they
  /// were: Undo merge puts them back with their files.
  Future<Set<String>> _mergeUndoFiles(VaultSession session) async {
    final answers = await DedupStore(_store).loadAnswers(session);
    final ids = <String>{};
    for (final record in answers.mergeRecords) {
      if (!record.undoable(_now)) continue;
      for (final json in [record.kept, ...record.removed]) {
        switch (mergeItemOf(record.kind, json)) {
          case final SecureNote note:
            ids.addAll([for (final file in note.files) file.id]);
          case final VaultFile item:
            ids.add(item.file.id);
        }
      }
    }
    return ids;
  }

  /// The biometric offer was answered.
  void biometricOffered() => state = state.copyWith(offerBiometric: false);

  /// The offer to replace the exposed vault's key pair was shown: it isn't
  /// shown again, though the health card's line stays until the key is replaced.
  Future<void> keyReplacementOffered() async {
    final session = state.session;
    state = state.copyWith(offerKeyReplacement: false);
    if (session != null) await _store.markKeyAsked(session).catchError((Object _) {});
  }

  /// Overwrites [session]'s in-memory private key bytes before dropping it.
  void _wipeSession(VaultSession? session) {
    if (session == null) return;
    session.secretKey.fillRange(0, session.secretKey.length, 0);
  }

  /// The keys a replacement of the vault's key left for saves given the old session go with a lock.
  void _forgetSuccessors() {
    if (_store case final LockSafeVaultStore store) unawaited(store.clearSuccessorsOnceSaved());
  }

  /// Locks the vault and forgets its keys and contents, clearing any active
  /// secret this app copied to the clipboard unless [clearClipboard] is false.
  void lock({bool clearClipboard = true}) {
    for (final hook in [...ref.read(beforeLockProvider)]) {
      hook();
    }
    _wipeSession(state.session);
    _forgetSuccessors();
    if (clearClipboard) unawaited(ref.read(secretClipboardProvider).clear().catchError((Object _) {}));
    state = VaultState(phase: VaultPhase.locked, vault: _describe());
  }

  /// The lock the app takes itself while it is out of sight: hiding the app,
  /// closing it, the end of a mail grant. It leaves the clipboard alone: with
  /// "Lock when hidden" the person copies a secret and leaves for the app to
  /// paste it in, and the copy's own timer, and on Android its alarm, clears it
  /// when the person's delay is over. A manual lock, the idle lock of an app
  /// on screen, a wipe and a deletion clear it.
  void lockAutomatically() => lock(clearClipboard: false);

  /// The removal beside the storage under way, or the last one: whether all of it ended well.
  Future<bool>? _removal;

  /// Every vault was wiped from the lock screen; setup comes next. Codes
  /// other apps could fill go too, every file attached to a note, every
  /// vault's biometric unlock key, every hardware device key, push
  /// registration, Credential Exchange export registration, active clipboard
  /// secret and every scheduled key reminder, so a reset leaves none behind;
  /// so does a shared item still waiting, with its file. The mark stays until
  /// all of it ended, and a launch that finds it does it again.
  void wiped() {
    _wipeSession(state.session);
    _forgetSuccessors();
    final storage = ref.read(keyValueStoreProvider);
    markVaultErase(storage);
    unawaited(ref.read(secretClipboardProvider).clear().catchError((Object _) {}));
    _start(_eraseBesideStorage(storage));
    state = VaultState(phase: VaultPhase.setup, vault: _describe());
  }

  void _start(Future<bool> removal) {
    _removal = removal;
    unawaited(removal);
  }

  Future<bool> _eraseBesideStorage(KeyValueStore storage) async {
    // Fails when the storage refused a removal: the vault is then still on the phone
    final written = storage.flush();
    // The hardware keys go only once the erase has reached the phone's storage, or it refused it
    final stored = written.catchError((Object _) {});
    final unlockKeys = ref.read(unlockKeysProvider);
    final deviceKeys = ref.read(deviceKeysProvider);
    final ended = await Future.wait([
      _attempt(() => written),
      _attempt(() => ref.read(pendingShareProvider.notifier).wipe()),
      _attempt(() => ref.read(keyRemindersProvider).cancelAll()),
      _attempt(() => ref.read(autofillPlatformProvider).removeAll()),
      _attempt(() => ref.read(pushTokensProvider).stop()),
      _attempt(_clearExports),
      _attempt(() => ref.read(attachmentStoreProvider).deleteAll()),
      _attempt(() => stored.then((_) => unlockKeys.deleteAll())),
      _attempt(() => stored.then((_) => deviceKeys.deleteAll())),
    ]);
    final done = !ended.contains(false);
    if (done) endVaultErase(storage);
    // Everything on the phone was asked to go, so this answers for what earlier removals left too
    if (ref.mounted) ref.read(removalFailedProvider.notifier).report(!done);
    return done;
  }

  /// Finishes at launch what an erase left: the storage's own, cut short; a vault the storage still holds because it
  /// refused the removal; and what is beside the storage, when the app was killed in the middle of it or a removal failed.
  void finishCutShortErase() {
    final storage = ref.read(keyValueStoreProvider);
    if (storage.getItem(keyErasing) != null) {
      eraseVaultsMarked(storage, _vaults, _vaults.finishCutShortErase);
      return wiped();
    }
    if (!vaultEraseUnfinished(storage)) return;
    vaultsStillStored(storage, _vaults).forEach(_vaults.removeVaultData);
    if (!_store.isVaultSetup()) return wiped();
    _start(_removeLeft(storage));
  }

  /// What an erase or a deletion left of vaults no longer stored, removed while there are other vaults: vault by vault,
  /// so nothing of theirs is touched. One under an id a vault now has is that vault's to replace, and is let be.
  Future<bool> _removeLeft(KeyValueStore storage) async {
    final left = vaultsLeft(storage);
    final stored = _vaults.allVaultIds();
    var done = true;
    for (final vault in left) {
      if (!stored.contains(vault.id)) done = await _removeBesideStorage(vault.id, vault.account) && done;
    }
    // What another deletion added meanwhile is for the next time
    if (done && vaultsLeft(storage).every(left.contains)) endVaultErase(storage);
    return _removalEnded(done);
  }

  /// Before setup makes a vault: what an erase or a deletion left behind is tried once more. When something is still
  /// left, gives the id the new vault is to take, a fresh one, so a later launch can go on removing the rest without
  /// touching the new vault; null for the usual first vault.
  Future<String?> finishRemovalsBeforeSetup() async {
    await _removal;
    final storage = ref.read(keyValueStoreProvider);
    if (_store.isVaultSetup()) return null;
    var done = true;
    if (finishCutShortDelete(storage, _vaults) case final cut?) done = await _removeBesideStorage(cut.id, cut.accountId);
    if (vaultEraseUnfinished(storage)) done = await _eraseBesideStorage(storage) && done;
    ref.read(removalFailedProvider.notifier).report(!done);
    return done ? null : VaultRegistry.newVaultId();
  }

  /// Tells the person when a deletion left something on the phone: on the setup screen, or, with other vaults left, in a
  /// message over the lock screen.
  bool _removalEnded(bool done) {
    if (done || !ref.mounted) return done;
    ref.read(removalFailedProvider.notifier).report(true);
    if (_store.isVaultSetup()) _toast('erase.leftBehind', const {}, ToastSeverity.error);
    return done;
  }

  /// Takes Klavidor out of other apps' lists, as an erase or the last vault's deletion does. An iPhone has no such list
  /// and no plugin for it, which is nothing left to remove: counted as a failure, the mark would never go.
  Future<void> _clearExports() async {
    try {
      await ref.read(credentialExportProvider).clearExports();
    } on CredentialExportException catch (error) {
      if (error.problem != CredentialExportProblem.unavailable) rethrow;
    }
  }

  /// Whether [removal] ended well. One that fails doesn't keep the others from running.
  Future<bool> _attempt(Future<void> Function() removal) async {
    try {
      await removal();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Locks, with the lock screen set to another listed vault.
  void switchVault(String id) {
    _vaults.rememberVault(id);
    _vaults.active = id;
    lock();
  }

  /// Deletes the open vault, its biometric unlock key, its hardware device
  /// keys and its scheduled key reminders; the lock screen or, if it was the
  /// last, setup comes next (with all device-wide registrations cleared).
  void deleteVault() {
    final id = _vaults.active;
    final accountId = ref.read(syncProvider).settings?.kemlock?.accountId;
    _wipeSession(state.session);
    _forgetSuccessors();
    unawaited(ref.read(secretClipboardProvider).clear().catchError((Object _) {}));
    final storage = ref.read(keyValueStoreProvider);
    // There is one deletion mark: what an earlier deletion still has to remove is kept with what an erase left
    if (deletionUnderWay(storage) case final earlier? when earlier.id != id) markVaultErase(storage, [earlier]);
    removeVaultMarked(storage, _vaults, id, accountId: accountId);
    // A certificate that only this vault used goes with it
    ref.read(certificatePinsProvider).keep(id, const [], vaults: _vaults.allVaultIds());
    final anyLeft = _store.isVaultSetup();
    _start(_removeBesideStorage(id, accountId).then(_removalEnded));
    state = VaultState(phase: anyLeft ? VaultPhase.locked : VaultPhase.setup, vault: _describe());
  }

  /// Finishes at launch a deletion the app was killed in the middle of: what is left stored, and beside the storage.
  void finishCutShortDeletion() {
    final cut = finishCutShortDelete(ref.read(keyValueStoreProvider), _vaults);
    if (cut != null) _start(_removeBesideStorage(cut.id, cut.accountId).then(_removalEnded));
  }

  /// Removes what the phone keeps of the deleted vault [id] outside the storage, with all device-wide registrations when
  /// no vault is left. The deletion's mark goes once all of it ended well, so a launch after a kill or a failure does it
  /// again. Gives whether it did.
  Future<bool> _removeBesideStorage(String id, String? accountId) async {
    final storage = ref.read(keyValueStoreProvider);
    final anyLeft = _store.isVaultSetup();
    // Fails when the storage refused a removal: the vault is then still on the phone
    final written = storage.flush();
    // The hardware keys go only once the vault's removal has reached the phone's storage, or it refused it
    final stored = written.catchError((Object _) {});
    final unlockKeys = ref.read(unlockKeysProvider);
    final deviceKeys = ref.read(deviceKeysProvider);
    Future<bool> attempt(Future<void> Function() removal) => _attempt(removal);
    Future<bool> attemptKey(Future<void> Function() removal) => _attempt(() => stored.then((_) => removal()));

    final ended = await Future.wait([
      attempt(() => written),
      attempt(() => ref.read(keyRemindersProvider).cancelVault(id)),
      attemptKey(() => unlockKeys.delete(id)),
      attempt(() => ref.read(attachmentStoreProvider).deleteVault(id)),
      if (anyLeft) ...[
        attempt(() => ref.read(autofillPlatformProvider).removeVault(id)),
        attemptKey(() => deviceKeys.delete(kmDeviceKeyTag(id))),
        if (accountId != null)
          // Core keeps the trusted-device key under one of two tags, and both go
          for (final tag in kmTrustTags(kmTrustTag(id, accountId))) attemptKey(() => deviceKeys.delete(tag)),
      ] else ...[
        attempt(() => ref.read(pendingShareProvider.notifier).wipe()),
        attempt(() => ref.read(autofillPlatformProvider).removeAll()),
        attemptKey(() => deviceKeys.deleteAll()),
        attempt(() => ref.read(pushTokensProvider).stop()),
        attempt(_clearExports),
      ],
    ]);
    // One that failed leaves the mark, and the next launch tries again
    final done = !ended.contains(false);
    if (done) endVaultDeletion(storage, id);
    return done;
  }

  /// Re-reads the open vault's name and visibility after Settings changed them.
  void vaultChanged() => state = state.copyWith(vault: _describe());

  /// Gives the open vault a new key pair under [password], with a new
  /// [kit] or none ([dropKit]) when it has one (openspec:
  /// replace-vault-key-pair). Sync stops while it runs, and the store holds
  /// every other load and save until it ends, so an edit made meanwhile is
  /// saved afterwards with the new key. Throws what
  /// [VaultStore.replaceKeyPair] throws; after [KeyReplacementIncomplete]
  /// the vault goes on with the new key pair all the same.
  ///
  /// A vault that needs a security key takes [proof], what
  /// [VaultStore.proveOwner] gave for its password and key, in place of
  /// the password alone (openspec: add-security-key-unlock, decision 10).
  Future<VaultSession> replaceKey(String password, {RecoveryKey? kit, bool dropKit = false, OwnerProof? proof}) async {
    final session = state.session;
    if (session == null) throw const VaultMissingError('The vault is locked.');
    state = state.copyWith(replacingKey: true);
    try {
      final next = await _store.replaceKeyPair(session, password, kit: kit, dropKit: dropKit, proof: proof);
      await keyReplaced(next);
      return next;
    } on KeyReplacementIncomplete catch (error) {
      await keyReplaced(error.session);
      rethrow;
    } finally {
      if (state.replacingKey) state = state.copyWith(replacingKey: false);
    }
  }

  /// The open vault's key pair was replaced: it goes on with [session], and
  /// offers biometric unlock again, which the replacement turned off.
  Future<void> keyReplaced(VaultSession session) async {
    // Locked meanwhile: the new key has no vault to open here, and is overwritten
    if (!state.isUnlocked) return _wipeSession(session);
    final offer = !state.vault.hidden && !_store.unlockMode().needsKey && await ref.read(unlockKeysProvider).status();
    if (!state.isUnlocked) return _wipeSession(session);
    final previous = state.session;
    state = state.copyWith(session: session, replacingKey: false, offerBiometric: offer, keyExposed: false, offerKeyReplacement: false);
    if (previous != null && !identical(previous.secretKey, session.secretKey)) {
      _wipeSession(previous);
    }
  }

  void passwordChanged(VaultSession session) {
    final previous = state.session;
    // The vault locked, or another one opened, while the new key was derived: the password is
    // changed, and the screen keeps what it has
    if (previous == null || !listEquals(previous.publicKey, session.publicKey)) {
      if (!identical(previous, session)) _wipeSession(session);
    } else if (!identical(previous, session)) {
      state = state.copyWith(session: session);
      if (!identical(previous.secretKey, session.secretKey)) _wipeSession(previous);
    }
    _toast('app.snack.passwordChanged');
  }

  /// Whether [session] is still the open one. What waits for a server, a
  /// prompt or a key derivation asks before it writes anything with the
  /// session it took before the wait: the vault may have locked meanwhile, or
  /// another one opened.
  bool stillOpen(VaultSession session) => identical(state.session, session) && !sessionWiped(session);

  /// Counts a change of the person's. Every change counts before its first wait, with what it shows written by then: a result
  /// worked out from the lists as they were (a sync, a move) is then not applied over it ([applySynced]).
  void _bump() => state = state.copyWith(revision: state.revision + 1);

  /// Takes what a failed save put into [kind]'s list, which made [written] of [before], back out of the list as it is by now
  /// ([takenBack]). Counted as a change, so a sync that read the list meanwhile does not write it in again.
  void _takeBack<T extends VaultEntry<T>>(_ItemList<T> kind, List<T> before, List<T> written) {
    final now = kind.read(state);
    state = kind.write(state, takenBack(before, written, now));
    _bump();
    final session = state.session;
    if (session == null || identical(now, written)) return;
    // Changed since the failed change went in: whatever saved the list meanwhile, a sync among them, stored that change with
    // it. Stored again without it, best effort, after any sync that is writing
    _applying = _applying
        .then((_) async {
          if (identical(state.session, session)) await kind.save(kind.read(state), session);
        })
        .catchError((Object _) {});
  }

  /// Says the person changed what the vault holds, in a way [applySynced] doesn't count: a sync that runs now is
  /// dropped and run again, rather than write its older lists back.
  void markChanged() => _bump();

  /// Adds an account, unless one with the same issuer and secret is saved already.
  Future<void> addAccount(OtpAccount data) async {
    final session = state.session;
    if (session == null) return;
    if (state.accounts.any((a) => _accountKey(a) == _accountKey(data))) {
      _toast('app.snack.accountExists', const {}, ToastSeverity.error);
      return;
    }
    final account = data.copyWith(id: newUuid(), addedAt: _now);
    final previous = state.allAccounts;
    final next = _touchAccounts([...previous, account]);
    state = state.copyWith(accounts: next);
    _bump();
    try {
      await _store.saveAccounts(next, session);
      _toast('app.snack.accountAdded', {'name': _displayName(data)});
    } catch (_) {
      if (identical(state.session, session)) _takeBack(_accounts, previous, next);
      _toast('app.snack.accountAddFailed', const {}, ToastSeverity.error);
    }
  }

  /// Adds several accounts at once (a Google Authenticator QR), skipping ones already saved.
  Future<void> addAccounts(List<OtpAccount> list) async {
    final session = state.session;
    if (session == null) return;
    final seen = {for (final a in state.accounts) _accountKey(a)};
    final now = _now;
    final fresh = <OtpAccount>[
      for (final data in list)
        if (seen.add(_accountKey(data))) data.copyWith(id: newUuid(), addedAt: now),
    ];
    final previous = state.allAccounts;
    final next = _touchAccounts([...previous, ...fresh]);
    state = state.copyWith(accounts: next);
    if (fresh.isNotEmpty) _bump();
    try {
      if (fresh.isNotEmpty) await _store.saveAccounts(next, session);
      _toast('app.snack.accountsAdded', {
        'count': fresh.length,
        'dupCount': list.length - fresh.length,
      }, fresh.isNotEmpty ? ToastSeverity.success : ToastSeverity.info);
    } catch (_) {
      if (identical(state.session, session)) _takeBack(_accounts, previous, next);
      _toast('app.snack.accountAddFailed', const {}, ToastSeverity.error);
    }
  }

  /// Saves an edited account; on failure the list goes back as it was. [from] is the copy a form opened on, for a save that may
  /// move the account: it tells which account is meant where the old id is an entry again.
  Future<void> updateAccount(OtpAccount updated, {CollectionPick? collection, OtpAccount? from}) async {
    final session = state.session;
    if (session == null) return;
    updated = _followed(updated, from: from);
    final held = state.allAccounts.firstWhereOrNull((a) => a.id == updated.id);
    if (!await _placeEdit(updated, held, collection, failed: 'app.snack.accountUpdateFailed')) return;
    final previous = state.allAccounts;
    final before = previous.firstWhereOrNull((a) => a.id == updated.id);
    // The next code of a counter is how the account is used, not a change to it: a member who may only view still takes it
    final used = before != null && _sameBut(updated.toJson(), before.toJson(), 'counter');
    if (!used && (_refusesWrite(updated, pick: collection) || (before != null && _refusesWrite(before)))) return;
    final back = before != null && _inTrash(before);
    final written = back ? _outOfTrash(updated) : updated;
    final next = _touchAccounts([for (final a in previous) a.id == written.id ? _keepingLinks(written, a) : a]);
    state = state.copyWith(accounts: next);
    _bump();
    try {
      await _store.saveAccounts(next, session);
      if (back) _saidBroughtBack(_displayName(written));
      await _afterMove(before, written);
    } catch (_) {
      if (identical(state.session, session)) _takeBack(_accounts, previous, next);
      _toast('app.snack.accountUpdateFailed', const {}, ToastSeverity.error);
    }
  }

  /// Saves a custom order: the given ids take positions 0, 1, 2… and the rest keep theirs, and so does a code of a space the
  /// person may not change.
  Future<void> reorderAccounts(List<String> orderedIds) async {
    final session = state.session;
    if (session == null) return;
    final position = {for (final (i, id) in orderedIds.indexed) id: i};
    final previous = state.allAccounts;
    final next = _touchAccounts([
      for (final a in previous) position.containsKey(a.id) && _mayWrite(a) ? a.copyWith(order: position[a.id]) : a,
    ]);
    state = state.copyWith(accounts: next);
    _bump();
    try {
      await _store.saveAccounts(next, session);
    } catch (_) {
      if (identical(state.session, session)) _takeBack(_accounts, previous, next);
      _toast('app.snack.accountUpdateFailed', const {}, ToastSeverity.error);
    }
  }

  /// Moves an account to the Trash, with Undo in the toast for a few seconds; the items linked to it keep naming it. With [forever]
  /// it is deleted for good instead (a code moved to a security key leaves the vault whole): Undo then puts it back, and the items
  /// linked to it stop naming it until then.
  Future<void> deleteAccount(OtpAccount removed, {bool forever = false}) async {
    if (!forever) return _trashItem(_accounts, removed);
    final session = state.session;
    removed = _followed(removed);
    if (session == null || _refusesWrite(_held(removed))) return;
    final index = state.allAccounts.indexWhere((a) => a.id == removed.id);
    _bump();
    try {
      // The account and the links to it go in one save of each list, all or none
      final dropped = await _removeEntries(session, [removed]);
      ref
          .read(toastsProvider.notifier)
          .show(
            _t('app.snack.accountDeleted', {'name': _displayName(removed)}),
            actionLabel: _t('app.undo'),
            onAction: () => unawaited(_restoreAccount(removed, index, session, relinked: dropped.ids)),
          );
    } catch (_) {
      _toast('app.snack.accountRemoveFailed', const {}, ToastSeverity.error);
    }
  }

  /// Puts a just-removed account back where it was, in the vault it was
  /// removed [from] and no other: the toast outlives a lock, and Undo tapped
  /// after another vault was opened would save the account into that one.
  /// The items [relinked] that named it name it again.
  Future<void> _restoreAccount(OtpAccount account, int index, VaultSession from, {List<String> relinked = const []}) async {
    final session = state.session;
    if (session == null || !identical(session, from) || state.allAccounts.any((a) => a.id == account.id)) return;
    final next = [...state.allAccounts]..insert(index < 0 ? state.allAccounts.length : index.clamp(0, state.allAccounts.length), account);
    // Stamped as just changed, so it outlives the deletion sync may already have shared
    final restored = _touchAccounts(next);
    final previous = state.allAccounts;
    state = state.copyWith(accounts: restored);
    _bump();
    try {
      await _store.saveAccounts(restored, session);
      await _relinkRestored(account, relinked);
    } catch (_) {
      if (identical(state.session, session)) _takeBack(_accounts, previous, restored);
      _toast('app.snack.accountAddFailed', const {}, ToastSeverity.error);
    }
  }

  /// Takes what an import brought: the merged lists the import dialog
  /// built, and the [passkeys], [keys], [notes], [keyAccounts] and [contacts]
  /// to add, of which the ones already held are skipped, but for a PGP key
  /// the vault holds another copy of: the two are combined into the held
  /// entry (openspec: add-pgp-key-editing, design decision 9). An import
  /// only adds, and so does a combination. The notes' files are stored
  /// already.
  Future<void> imported(
    List<OtpAccount> accounts,
    List<BackupService> services, {
    List<Passkey> passkeys = const [],
    List<VaultKey> keys = const [],
    List<SecureNote> notes = const [],
    List<KeyAccount> keyAccounts = const [],
    List<Contact> contacts = const [],
    List<Login> logins = const [],
    List<PaymentCard> cards = const [],
    List<Identity> identities = const [],
    List<VaultFile> files = const [],
  }) async {
    final session = state.session;
    if (session == null) return;
    final held = {for (final entry in entriesOf(state.lists)) entry.id};
    final places = {for (final entry in entriesOf(state.lists)) entry.id: entry.spaceId ?? ''};
    try {
      final nextAccounts = _touchAccounts(accounts);
      final nextServices = _touchServices(services);
      final previousAccounts = state.allAccounts;
      final previousServices = state.allBackupServices;
      state = state.copyWith(accounts: nextAccounts, backupServices: nextServices);
      _bump();
      var accountsSaved = false;
      try {
        await _store.saveAccounts(nextAccounts, session);
        accountsSaved = true;
        await _store.saveBackupServices(nextServices, session);
      } catch (_) {
        if (identical(state.session, session)) {
          if (!accountsSaved) _takeBack(_accounts, previousAccounts, nextAccounts);
          _takeBack(_services, previousServices, nextServices);
        }
        rethrow;
      }
      if (passkeys.isNotEmpty && await addPasskeys(passkeys) == null) throw StateError('The passkeys were not saved');
      await _importKeys(keys, session);
      final heldNotes = {for (final note in liveItems(state.allNotes)) note.id};
      await _addAll(_notes, [
        for (final note in notes)
          if (heldNotes.add(note.id)) note,
      ], session);
      if (await addKeyAccounts(keyAccounts) == null) throw StateError('The accounts on a key were not saved');
      // The caller left out the contacts whose key the vault holds; one whose id is taken gets another
      final heldContacts = {for (final contact in liveItems(state.allContacts)) contact.id};
      await _addAll(_contacts, [
        for (final contact in contacts) heldContacts.add(contact.id) ? contact : contact.copyWith(id: newUuid()),
      ], session);
      final heldLogins = {for (final login in liveItems(state.allLogins)) login.id};
      await _addAll(_logins, [
        for (final login in logins)
          if (heldLogins.add(login.id)) login,
      ], session);
      final heldCards = {for (final card in liveItems(state.allCards)) card.id};
      await _addAll(_cards, [
        for (final card in cards)
          if (heldCards.add(card.id)) card,
      ], session);
      final heldIdentities = {for (final identity in liveItems(state.allIdentities)) identity.id};
      await _addAll(_identities, [
        for (final identity in identities)
          if (heldIdentities.add(identity.id)) identity,
      ], session);
      final heldFiles = {for (final item in liveItems(state.allFiles)) item.id};
      await _addAll(_files, [
        for (final item in files)
          if (heldFiles.add(item.id)) item,
      ], session);
      // What the import put into another space than it was in changed owner
      await giveNewIds([
        for (final entry in entriesOf(state.lists))
          if (places[entry.id] case final place? when place != (entry.spaceId ?? '') && needsNewIdToMove(entry.id)) entry.id,
      ]);
      // What the import added, of every kind: the lists it was given hold what the vault had too
      _toast('app.snack.importedItems', {'count': entriesOf(state.lists).where((entry) => !held.contains(entry.id)).length});
    } catch (_) {
      _toast('app.snack.importFailed', const {}, ToastSeverity.error);
    }
  }

  /// An import stopped before anything was saved, since the vault it was started in locked or another was opened.
  void importStopped() => _toast('import.snack.stopped', const {}, ToastSeverity.error);

  /// An import failed before the vault could save it.
  void importFailed() => _toast('app.snack.importFailed', const {}, ToastSeverity.error);

  /// Adds a service with its codes, all unused, and the custom [fields] it was given.
  Future<void> addBackupService(
    String serviceName,
    List<String> codes, {
    String? name,
    List<WebsiteRule> websites = const [],
    List<CustomField> fields = const [],
  }) async {
    final session = state.session;
    if (session == null) return;
    final made = websitesOf(websites);
    final service = BackupService(
      id: newUuid(),
      serviceName: serviceName,
      codes: [for (final code in codes) BackupCode(code: code)],
      fields: fields,
      addedAt: _now,
    ).copyWith(name: name == null || name.isEmpty ? unset : name, websites: made.websites ?? unset, uris: made.uris ?? unset);
    final previous = state.allBackupServices;
    final next = _touchServices([...previous, service]);
    state = state.copyWith(backupServices: next);
    _bump();
    try {
      await _store.saveBackupServices(next, session);
      _toast('app.snack.backupSaved', {'name': serviceName});
    } catch (_) {
      if (identical(state.session, session)) _takeBack(_services, previous, next);
      _toast('app.snack.backupSaveFailed', const {}, ToastSeverity.error);
    }
  }

  /// Saves an edited service; on failure the list goes back as it was. [from] is as for [updateAccount].
  Future<void> updateBackupService(BackupService updated, {CollectionPick? collection, BackupService? from}) async {
    final session = state.session;
    if (session == null) return;
    updated = _followed(updated, from: from);
    final held = state.allBackupServices.firstWhereOrNull((s) => s.id == updated.id);
    if (!await _placeEdit(updated, held, collection, failed: 'app.snack.backupUpdateFailed')) return;
    final previous = state.allBackupServices;
    final before = previous.firstWhereOrNull((s) => s.id == updated.id);
    // Crossing a code off as used is how the list is used, not a change to it: a member who may only view still does
    final used =
        before != null &&
        const ListEquality<String>().equals([for (final c in updated.codes) c.code], [for (final c in before.codes) c.code]) &&
        _sameBut(updated.toJson(), before.toJson(), 'codes');
    if (!used && (_refusesWrite(updated, pick: collection) || (before != null && _refusesWrite(before)))) return;
    final back = before != null && _inTrash(before);
    final written = back ? _outOfTrash(updated) : updated;
    final next = _touchServices([for (final s in previous) s.id == written.id ? _keepingLinks(written, s) : s]);
    state = state.copyWith(backupServices: next);
    _bump();
    try {
      await _store.saveBackupServices(next, session);
      if (back) _saidBroughtBack(written.serviceName);
      await _afterMove(before, written);
    } catch (_) {
      if (identical(state.session, session)) _takeBack(_services, previous, next);
      _toast('app.snack.backupUpdateFailed', const {}, ToastSeverity.error);
    }
  }

  /// Whether [a] and [b] differ in nothing but [member].
  bool _sameBut(Map<String, Object?> a, Map<String, Object?> b, String member) =>
      canonical({...a}..remove(member)) == canonical({...b}..remove(member));

  /// Marks one backup code used or unused, against the latest saved list.
  Future<void> setBackupCodeUsed(String serviceId, int index, bool used) async {
    final service = state.allBackupServices.where((s) => s.id == serviceId).firstOrNull;
    if (service == null) return;
    final now = ref.read(clockProvider)();
    await updateBackupService(
      service.copyWith(
        codes: [for (final (i, code) in service.codes.indexed) i == index ? markCode(code, used: used, now: now) : code],
      ),
    );
  }

  /// Removes a backup-codes entry; the items linked to it stop naming it.
  Future<void> deleteBackupService(String id) async {
    final session = state.session;
    if (session == null) return;
    final removed = state.allBackupServices.firstWhereOrNull((s) => s.id == id);
    if (removed != null && _refusesWrite(removed)) return;
    _bump();
    try {
      if (removed != null) {
        // The entry and the links to it go in one save of each list, all or none
        await _removeEntries(session, [removed]);
      }
      _toast('app.snack.backupDeleted');
    } catch (_) {
      _toast('app.snack.backupDeleteFailed', const {}, ToastSeverity.error);
    }
  }

  /// Marks the breach Have I Been Pwned calls [name] dealt with for the accounts and
  /// backup-code lists with these ids, in one go, with Undo in the toast for a few
  /// seconds (openspec: breach-alerts). It is kept on each entry, so sync and exports
  /// carry it. A failed save puts the lists back.
  Future<void> dismissBreach(String name, {Iterable<String> accountIds = const [], Iterable<String> serviceIds = const []}) async {
    final asked = <VaultEntry<Object?>>[
      for (final a in state.allAccounts)
        if (accountIds.contains(a.id) && !(a.breachesDismissed?.contains(name) ?? false)) a,
      for (final s in state.allBackupServices)
        if (serviceIds.contains(s.id) && !(s.breachesDismissed?.contains(name) ?? false)) s,
    ];
    // What a space the person may not change holds is not marked: the mark would stay on this phone alone
    final marked = asked.where(_mayWrite).toList();
    if (marked.isEmpty) {
      if (asked.isNotEmpty) _refusesWrite(asked.first);
      return;
    }
    final accounts = {for (final account in marked.whereType<OtpAccount>()) account.id};
    final services = {for (final service in marked.whereType<BackupService>()) service.id};
    final saved = await _saveBreachMarks(
      accounts: [
        for (final a in state.allAccounts) accounts.contains(a.id) ? a.copyWith(breachesDismissed: [...?a.breachesDismissed, name]) : a,
      ],
      services: [
        for (final s in state.allBackupServices)
          services.contains(s.id) ? s.copyWith(breachesDismissed: [...?s.breachesDismissed, name]) : s,
      ],
    );
    if (!saved) return;
    ref
        .read(toastsProvider.notifier)
        .show(
          _t('breaches.snack.dealtWith'),
          actionLabel: _t('app.undo'),
          onAction: () => unawaited(_restoreBreach(name, accounts, services)),
        );
  }

  /// Makes a breach just marked dealt with new again for the same entries.
  Future<void> _restoreBreach(String name, Set<String> accounts, Set<String> services) async {
    List<String>? without(List<String>? names) {
      final rest = [...?names?.where((other) => other != name)];
      return rest.isEmpty ? null : rest;
    }

    await _saveBreachMarks(
      accounts: [
        for (final a in state.allAccounts)
          accounts.contains(a.id) ? a.copyWith(breachesDismissed: without(a.breachesDismissed) ?? unset) : a,
      ],
      services: [
        for (final s in state.allBackupServices)
          services.contains(s.id) ? s.copyWith(breachesDismissed: without(s.breachesDismissed) ?? unset) : s,
      ],
    );
  }

  /// Saves both lists after a breach was marked or unmarked, stamping the entries that
  /// changed. False, with the lists as they were, when a save failed.
  Future<bool> _saveBreachMarks({required List<OtpAccount> accounts, required List<BackupService> services}) async {
    final session = state.session;
    if (session == null) return false;
    final previousAccounts = state.allAccounts;
    final previousServices = state.allBackupServices;
    final nextAccounts = _touchAccounts(accounts);
    final nextServices = _touchServices(services);
    state = state.copyWith(accounts: nextAccounts, backupServices: nextServices);
    _bump();
    var accountsSaved = false;
    try {
      await _store.saveAccounts(nextAccounts, session);
      accountsSaved = true;
      await _store.saveBackupServices(nextServices, session);
      return true;
    } catch (_) {
      var accountsBack = previousAccounts;
      if (identical(state.session, session)) {
        _takeBack(_accounts, previousAccounts, nextAccounts);
        _takeBack(_services, previousServices, nextServices);
        accountsBack = state.allAccounts;
      }
      // The accounts went in before the backup codes failed: put them back as they were
      if (accountsSaved) await _store.saveAccounts(accountsBack, session).catchError((Object _) {});
      _toast('breaches.snack.failed', const {}, ToastSeverity.error);
      return false;
    }
  }

  // ─── Vault items ───────────────────────────────────────────────────────────

  late final _notes = _ItemList<SecureNote>(
    read: (state) => state.allNotes,
    write: (state, notes) => state.copyWith(notes: notes),
    save: (notes, session) => _store.saveNotes(notes, session),
    name: (note) => note.title,
    messages: const _ItemMessages(
      added: 'vault.snack.noteAdded',
      addFailed: 'vault.snack.noteAddFailed',
      updateFailed: 'vault.snack.noteUpdateFailed',
      removed: 'vault.snack.noteRemoved',
      removeFailed: 'vault.snack.noteRemoveFailed',
    ),
  );

  /// Adds a new note, as of now; true once it is saved. [collection] is what the form picked for it, as for every add and
  /// update here ([_place]).
  Future<bool> addNote(SecureNote note, {CollectionPick? collection}) => _addItem(
    _notes,
    note.copyWith(addedAt: _now, updatedAt: unset),
    collection: collection,
  );

  /// Saves an edited note; on failure the list goes back as it was, and false.
  Future<bool> updateNote(SecureNote note, {SecureNote? from, SecureNote? opened, CollectionPick? collection}) =>
      _updateItem(_notes, note, from: from, opened: opened, collection: collection);

  /// Moves a note to the Trash, with Undo in the toast for a few seconds.
  Future<void> deleteNote(SecureNote note) => _trashItem(_notes, note);

  late final _logins = _ItemList<Login>(
    read: (state) => state.allLogins,
    write: (state, logins) => state.copyWith(logins: logins),
    save: (logins, session) => _store.saveLogins(logins, session),
    name: (login) => login.name,
    messages: const _ItemMessages(
      added: 'vault.snack.loginAdded',
      addFailed: 'vault.snack.loginAddFailed',
      updateFailed: 'vault.snack.loginUpdateFailed',
      removed: 'vault.snack.loginRemoved',
      removeFailed: 'vault.snack.loginRemoveFailed',
    ),
  );

  /// Adds a new login, as of now, its password changed now too; true once it is saved.
  Future<bool> addLogin(Login login, {CollectionPick? collection}) => _addItem(
    _logins,
    login.copyWith(addedAt: _now, updatedAt: unset, passwordChangedAt: (login.password?.isNotEmpty ?? false) ? _now : unset),
    collection: collection,
  );

  /// Saves an edited login. A changed password keeps the one it replaces
  /// among the previous passwords; on failure the list goes back as it was,
  /// and false. With [from], the copy the form opened on, only what the person
  /// changed is applied over the login as the vault holds it now ([rebasedEdit];
  /// [opened] is what the form gave as it opened).
  Future<bool> updateLogin(Login edited, {Login? from, Login? opened, CollectionPick? collection}) {
    // Before it is looked up: a form's copy may have the id the login had when it opened, and the pick goes by this one
    edited = _followed(edited, from: from);
    final current = state.allLogins.firstWhereOrNull((login) => login.id == edited.id);
    var next = edited;
    if (current != null && from != null) {
      next = rebasedEdit(original: from, opened: opened ?? from, edited: edited, current: current);
    }
    if (current != null && current.password != next.password) {
      next = next.copyWith(password: current.password ?? unset).withPassword(next.password, _now);
    }
    // Not followed again: it may be on its way to another space, where the old id leads to the other item
    return _updateItem(_logins, next, collection: collection, followed: true);
  }

  /// Saves [changed], logins already in the vault, in one save of the list: a security finding's dismissal on every login of a reuse
  /// group, or the addresses a report switched to https. A failed save puts the list back as it was, with a toast, and false.
  Future<bool> replaceLogins(Iterable<Login> changed) async {
    final session = state.session;
    if (session == null) return false;
    final replacements = {for (final login in changed.map(_followed<Login>)) login.id: login};
    final previous = state.allLogins;
    // Nothing is written into or out of a space the person may not change
    final closed = [
      for (final login in previous)
        if (replacements[login.id] case final next? when !_mayWrite(login) || !_mayWrite(next)) login.id,
    ];
    if (closed.isNotEmpty) {
      closed.forEach(replacements.remove);
      _toast('space.item.readOnly', const {}, ToastSeverity.error);
      if (replacements.isEmpty) return false;
    }
    // One moved to the Trash since the caller read it is left there
    final next = _stamp([for (final login in previous) login.isTrashed ? login : replacements[login.id] ?? login], previous);
    state = _logins.write(state, next);
    _bump();
    try {
      await _logins.save(next, session);
      return true;
    } catch (_) {
      if (identical(state.session, session)) _takeBack(_logins, previous, next);
      _toast('security.saveFailed', const {}, ToastSeverity.error);
      return false;
    }
  }

  /// Deletes one of a login's previous passwords for good.
  Future<bool> deletePreviousPassword(Login login, PreviousPassword previous) {
    // The login as the vault holds it now: the sheet's copy may be older than a sync
    final held = _held(login) as Login;
    final rest = [...?held.previousPasswords]..remove(previous);
    return _updateItem(_logins, held.copyWith(previousPasswords: rest.isEmpty ? unset : rest));
  }

  /// Moves a login to the Trash, with Undo in the toast for a few seconds. Its account stays.
  Future<void> deleteLogin(Login login) => _trashItem(_logins, login);

  late final _cards = _ItemList<PaymentCard>(
    read: (state) => state.allCards,
    write: (state, cards) => state.copyWith(cards: cards),
    save: (cards, session) => _store.saveCards(cards, session),
    name: (card) => card.name,
    messages: const _ItemMessages(
      added: 'vault.snack.cardAdded',
      addFailed: 'vault.snack.cardAddFailed',
      updateFailed: 'vault.snack.cardUpdateFailed',
      removed: 'vault.snack.cardRemoved',
      removeFailed: 'vault.snack.cardRemoveFailed',
    ),
  );

  /// Adds a new card, as of now; true once it is saved.
  Future<bool> addCard(PaymentCard card, {CollectionPick? collection}) => _addItem(
    _cards,
    card.copyWith(addedAt: _now, updatedAt: unset),
    collection: collection,
  );

  /// Saves an edited card; on failure the list goes back as it was, and false.
  Future<bool> updateCard(PaymentCard card, {PaymentCard? from, PaymentCard? opened, CollectionPick? collection}) =>
      _updateItem(_cards, card, from: from, opened: opened, collection: collection);

  /// Removes a card, with Undo in the toast for a few seconds.
  Future<void> deleteCard(PaymentCard card) => _trashItem(_cards, card);

  late final _identities = _ItemList<Identity>(
    read: (state) => state.allIdentities,
    write: (state, identities) => state.copyWith(identities: identities),
    save: (identities, session) => _store.saveIdentities(identities, session),
    name: (identity) => identity.name,
    messages: const _ItemMessages(
      added: 'vault.snack.identityAdded',
      addFailed: 'vault.snack.identityAddFailed',
      updateFailed: 'vault.snack.identityUpdateFailed',
      removed: 'vault.snack.identityRemoved',
      removeFailed: 'vault.snack.identityRemoveFailed',
    ),
  );

  /// Adds a new identity, as of now; true once it is saved.
  Future<bool> addIdentity(Identity identity, {CollectionPick? collection}) => _addItem(
    _identities,
    identity.copyWith(addedAt: _now, updatedAt: unset),
    collection: collection,
  );

  /// Saves an edited identity; on failure the list goes back as it was, and false.
  Future<bool> updateIdentity(Identity identity, {Identity? from, Identity? opened, CollectionPick? collection}) =>
      _updateItem(_identities, identity, from: from, opened: opened, collection: collection);

  /// Removes an identity, with Undo in the toast for a few seconds.
  Future<void> deleteIdentity(Identity identity) => _trashItem(_identities, identity);

  late final _settings = _ItemList<ReportSettings>(
    read: (state) => state.reportSettings,
    write: (state, settings) => state.copyWith(reportSettings: settings),
    save: (settings, session) => _store.saveSettings(settings, session),
    name: (settings) => settings.id,
    messages: const _ItemMessages(
      added: 'security.saveFailed',
      addFailed: 'security.saveFailed',
      updateFailed: 'security.saveFailed',
      removed: 'security.saveFailed',
      removeFailed: 'security.saveFailed',
    ),
  );

  /// Changes the account's report settings, each one that differs stamped now (docs/security-reports.md, section 7): the one item
  /// the settings live in is made on the first change, with the id every device of the account computes, so two first writes merge
  /// instead of making two items. A change to a setting that already has the value does nothing and is true. False, with a toast,
  /// when the save fails; the list goes back as it was.
  Future<bool> changeReportSettings({bool? leakCheck, bool? listRefresh, int? oldPasswordDays}) async {
    final session = state.session;
    if (session == null) return false;
    final held = state.reportSettings.isEmpty ? null : state.reportSettings.reduce((merged, item) => merged.merge(item));
    final id = held?.id ?? reportSettingsIdFor(ref.read(syncProvider).settings?.kemlock?.accountId, state.vault.id);
    final current = held ?? ReportSettings.defaults(id);
    final next = current.copyWith(leakCheck: leakCheck, listRefresh: listRefresh, oldPasswordDays: oldPasswordDays, now: _now);
    if (next == current) return true;
    final previous = state.reportSettings;
    // An item the vault holds under another id (a vault that moved to a server account) stays, and the merge reads both
    final written = [
      next,
      for (final item in previous)
        if (item.id != next.id) item,
    ];
    state = _settings.write(state, written);
    _bump();
    try {
      await _settings.save(written, session);
      return true;
    } catch (_) {
      if (identical(state.session, session)) _takeBack(_settings, previous, written);
      _toast('security.saveFailed', const {}, ToastSeverity.error);
      return false;
    }
  }

  late final _files = _ItemList<VaultFile>(
    read: (state) => state.allFiles,
    write: (state, files) => state.copyWith(files: files),
    save: (files, session) => _store.saveFiles(files, session),
    name: (file) => file.name,
    messages: const _ItemMessages(
      added: 'files.snack.added',
      addFailed: 'files.snack.addFailed',
      updateFailed: 'files.snack.updateFailed',
      removed: 'files.snack.removed',
      removeFailed: 'files.snack.removeFailed',
    ),
  );

  /// Adds a File item, whose `addedAt` the caller set from the clock and whose sealed file is stored already; true once it is saved.
  Future<bool> addFile(VaultFile file) => _addItem(_files, file);

  /// Saves an edited File item; on failure the list goes back as it was, and false.
  Future<bool> updateFile(VaultFile file, {VaultFile? from, VaultFile? opened, CollectionPick? collection}) =>
      _updateItem(_files, file, from: from, opened: opened, collection: collection);

  /// Removes a File item, with Undo in the toast for a few seconds. Its stored file stays until the sweep at unlock finds that no
  /// item names it, as the file of a removed note attachment does, so Undo still has it.
  Future<void> deleteFile(VaultFile file) => _trashItem(_files, file);

  /// Takes in what AutoFill saved while the vault was locked (openspec:
  /// add-passwords, design decision 9), oldest first. A saved login updates
  /// the login of the same id, or else of the same site and username: a
  /// different password goes in, the old one kept among the previous
  /// passwords; the same password changes nothing. One that matches no
  /// login, or a login deleted since, is added. A generated password is
  /// kept unless a login holds it. A login of a space the person may not change
  /// is left as it is, and what was saved over it becomes a login of their own.
  /// One save for all, no toast; the counts of
  /// logins added and updated, or null when a save failed and nothing changed.
  /// Taking the same records again changes nothing.
  Future<({int added, int updated})?> takeLoginRecords(List<LoginInboxRecord> records, {PublicSuffixList? suffixes}) async {
    final session = state.session;
    if (session == null) return null;
    final previous = state.allLogins;
    final logins = [...previous];
    final generated = [...state.generated];
    var added = 0;
    var updated = 0;
    String? folded(String? username) => username?.trim().toLowerCase();
    bool sameSite(Login login, String site) => loginDomains(login, suffixes: suffixes).any((domain) => hostMatches(site, domain));
    for (final record in [...records]..sort((a, b) => a.at.compareTo(b.at))) {
      if (record.isGenerated) {
        if (!generated.any((g) => g.password == record.password) && !logins.any((l) => l.password == record.password)) {
          generated.add(GeneratedPassword(password: record.password, site: record.site, at: record.at));
        }
        continue;
      }
      bool theirs(Login login) =>
          record.site != null && !login.isTrashed && sameSite(login, record.site!) && folded(login.username) == folded(record.username);
      // A login of a space the person may not change is not written: what they saved is kept as their own
      // A login given a new id since the phone saved this goes by that one
      final recordId = ref.read(newIdsProvider.notifier).current(record.id!);
      var match = logins.indexWhere((login) => login.id == recordId && _mayWrite(login));
      // A login in the Trash is not the one the person signs in with: a new one is saved beside it
      if (match < 0) match = logins.indexWhere((login) => _mayWrite(login) && theirs(login));
      if (match < 0) {
        final shared = logins.firstWhereOrNull((login) => !_mayWrite(login) && (login.id == recordId || theirs(login)));
        // The shared login holds this password, or the copy kept from an earlier take of this record does
        final held =
            shared != null &&
            logins.any(
              (login) =>
                  !login.isTrashed &&
                  login.password == record.password &&
                  folded(login.username) == folded(record.username) &&
                  (record.site == null || sameSite(login, record.site!)),
            );
        if (held) {
          generated.removeWhere((g) => g.password == record.password);
          continue;
        }
        logins.add(shared == null ? record.toLogin() : record.toLogin().copyWith(id: newUuid()));
        added++;
      } else if (logins[match].isTrashed) {
        // The login was deleted since, and saved again: it comes back out of the Trash with the password
        logins[match] = logins[match].restoredFromTrash(record.at).withPassword(record.password, record.at);
        added++;
      } else if (logins[match].password != record.password) {
        logins[match] = logins[match].withPassword(record.password, record.at);
        updated++;
      }
      generated.removeWhere((g) => g.password == record.password);
    }
    final generatedChanged = generated.length != state.generated.length || !generated.every(state.generated.contains);
    if (added == 0 && updated == 0 && !generatedChanged) return (added: 0, updated: 0);
    final next = _stamp(logins, previous);
    final previousGenerated = state.generated;
    state = state.copyWith(logins: next, generated: generated);
    if (added > 0 || updated > 0) _bump();
    try {
      if (added > 0 || updated > 0) await _store.saveLogins(next, session);
      if (generatedChanged) await _store.saveGenerated(generated, session);
    } catch (_) {
      if (identical(state.session, session)) {
        _takeBack(_logins, previous, next);
        // And what this take added to or took from the generator's history, which may hold more by now
        state = state.copyWith(
          generated: [
            for (final value in state.generated)
              if (!generated.contains(value) || previousGenerated.contains(value)) value,
            for (final value in previousGenerated)
              if (!generated.contains(value) && !state.generated.contains(value)) value,
          ],
        );
      }
      return null;
    }
    return (added: added, updated: updated);
  }

  /// Keeps a value the app's own generator gave and the person copied or used, or a username or an alias a service made, in the
  /// history under "Recently generated" (the same one AutoFill's passwords are in). A value already there is moved to the end, and a
  /// password a saved login holds is not kept. True once saved or when nothing was to be kept; false when no vault is open or the
  /// save failed, which the person is not told of: the value is theirs either way.
  Future<bool> rememberGenerated(GeneratedPassword item) async {
    final session = state.session;
    if (session == null || item.password.isEmpty) return false;
    // A password a saved login holds is in the vault already: it is not kept again (nothing to keep, so no failure)
    if (!item.isUsername && state.logins.any((login) => login.password == item.password)) return true;
    final next = withGenerated(state.generated, item);
    try {
      await _store.saveGenerated(next, session);
    } catch (_) {
      return false;
    }
    state = state.copyWith(generated: next);
    return true;
  }

  /// Keeps a password the app's own generator made (copied or used), through [rememberGenerated].
  Future<bool> recordGenerated(String password) => rememberGenerated(GeneratedPassword(password: password, at: _now));

  /// Forgets every generated password, the history's "Clear history"; true once saved.
  Future<bool> clearGenerated() async {
    final session = state.session;
    if (session == null) return false;
    if (state.generated.isEmpty) return true;
    try {
      await _store.saveGenerated(const [], session);
    } catch (_) {
      return false;
    }
    state = state.copyWith(generated: const []);
    return true;
  }

  /// Forgets a generated password; true once saved.
  Future<bool> deleteGenerated(GeneratedPassword item) async {
    final session = state.session;
    if (session == null) return false;
    final next = [...state.generated]..remove(item);
    try {
      await _store.saveGenerated(next, session);
    } catch (_) {
      return false;
    }
    state = state.copyWith(generated: next);
    return true;
  }

  late final _keys = _ItemList<VaultKey>(
    read: (state) => state.allKeys,
    write: (state, keys) => state.copyWith(keys: keys),
    save: (keys, session) => _store.saveKeys(keys, session),
    name: (key) => key.name,
    messages: const _ItemMessages(
      added: 'vault.snack.keyAdded',
      addFailed: 'vault.snack.keyAddFailed',
      updateFailed: 'vault.snack.keyUpdateFailed',
      removed: 'vault.snack.keyRemoved',
      removeFailed: 'vault.snack.keyRemoveFailed',
    ),
  );

  /// The key in the vault that is [key], by [keyIdentity]: a PGP key by its
  /// primary fingerprint, whatever else differs; any other by its key pair.
  VaultKey? heldKey(VaultKey key) {
    final identity = keyIdentity(key);
    final held = state.allKeys.where((other) => keyIdentity(other) == identity);
    // A live copy first: a merge leaves the copies it took in the Trash
    return held.firstWhereOrNull((other) => other.trashedAt == null) ?? held.firstOrNull;
  }

  /// Adds a key pair, unless the vault holds it already; true once it is saved.
  Future<bool> addKey(VaultKey key) async {
    if (heldKey(key) case final held?) {
      if (held.trashedAt != null) {
        _offerRestore(held, 'vault.snack.keyInTrash', held.name);
      } else {
        _toast('vault.snack.keyExists', {'name': held.name}, ToastSeverity.error);
      }
      return false;
    }
    return _addItem(_keys, key.copyWith(addedAt: _now, updatedAt: unset));
  }

  /// Saves a key's new name, note or tags; on failure the list goes back as it was, and false.
  Future<bool> updateKey(VaultKey key, {VaultKey? from, VaultKey? opened, CollectionPick? collection}) =>
      _updateItem(_keys, key, from: from, opened: opened, collection: collection);

  /// Saves the PGP key [key] with the new halves [private] and [public] of a
  /// change to it or of a merge with another copy (openspec:
  /// add-pgp-key-editing), under its id, with a new `updatedAt`, once they
  /// are checked against the key as the vault holds it now: they read, have
  /// its primary fingerprint, and hold every packet it held. True once
  /// saved; false, the vault as it was, when a check fails, the key is gone
  /// or the save failed.
  Future<bool> replaceKeyHalves(VaultKey key, Uint8List private, Uint8List public) async {
    key = _followed(key);
    var held = state.allKeys.where((other) => other.id == key.id).firstOrNull;
    // A copy in the Trash is taken out first, or the update would go where no list shows it
    if (held?.trashedAt != null) {
      await restoreFromTrash([key.id], quiet: true);
      held = state.keys.where((other) => other.id == key.id).firstOrNull;
    }
    final grown = held == null ? null : grownPgpKey(held, private, public);
    if (grown == null) {
      _toast(_keys.messages.updateFailed, const {}, ToastSeverity.error);
      return false;
    }
    return _updateItem(_keys, grown);
  }

  /// Moves a key to the Trash, with Undo in the toast for a few seconds.
  Future<void> deleteKey(VaultKey key) => _trashItem(_keys, key);

  late final _contacts = _ItemList<Contact>(
    read: (state) => state.allContacts,
    write: (state, contacts) => state.copyWith(contacts: contacts),
    save: (contacts, session) => _store.saveContacts(contacts, session),
    name: (contact) => contact.name,
    messages: const _ItemMessages(
      added: 'vault.snack.contactAdded',
      addFailed: 'vault.snack.contactAddFailed',
      updateFailed: 'vault.snack.contactUpdateFailed',
      removed: 'vault.snack.contactRemoved',
      removeFailed: 'vault.snack.contactRemoveFailed',
    ),
  );

  /// Adds someone's public key, as of now; true once it is saved. The
  /// caller has read and checked the key, and made sure the vault holds
  /// neither it nor a key pair of the same fingerprint.
  Future<bool> addContact(Contact contact) => _addItem(_contacts, contact.copyWith(addedAt: _now, updatedAt: unset));

  /// Saves a changed contact: its name, its note, its check or its key. On
  /// failure the list goes back as it was, and false.
  Future<bool> updateContact(Contact contact, {Contact? from, Contact? opened}) =>
      _updateItem(_contacts, contact, from: from, opened: opened);

  /// Removes a contact, with Undo in the toast for a few seconds.
  Future<void> deleteContact(Contact contact) => _deleteItem(_contacts, contact);

  late final _passkeys = _ItemList<Passkey>(
    read: (state) => state.allPasskeys,
    write: (state, passkeys) => state.copyWith(passkeys: passkeys),
    save: (passkeys, session) => _store.savePasskeys(passkeys, session),
    name: (passkey) => passkey.displayName,
    messages: const _ItemMessages(
      added: 'vault.snack.passkeyAdded',
      addFailed: 'vault.snack.passkeyAddFailed',
      updateFailed: 'vault.snack.passkeyUpdateFailed',
      removed: 'vault.snack.passkeyRemoved',
      removeFailed: 'vault.snack.passkeyRemoveFailed',
    ),
  );

  /// Adds a passkey, unless one with its credential id is in the vault
  /// already; true once it is saved.
  Future<bool> addPasskey(Passkey passkey) async {
    final same = state.allPasskeys.where((other) => other.credentialId == passkey.credentialId);
    if (same.firstWhereOrNull((other) => other.trashedAt == null) ?? same.firstOrNull case final held?) {
      if (held.trashedAt != null) {
        _offerRestore(held, 'vault.snack.passkeyInTrash', held.displayName);
      } else {
        _toast('vault.snack.passkeyExists', {'name': passkey.displayName}, ToastSeverity.error);
      }
      return false;
    }
    return _addItem(_passkeys, passkey.copyWith(addedAt: passkey.addedAt == 0 ? _now : passkey.addedAt, updatedAt: unset));
  }

  /// Credential ids a server didn't take, which AutoFill's inbox may still bring in.
  final _refusedPasskeys = <String>{};

  /// The credential ids of every passkey held, those in the Trash included.
  Set<String> passkeyIds() => {for (final passkey in state.allPasskeys) passkey.credentialId};

  /// Takes out a passkey the server didn't take, into the Trash, now or when the inbox brings it.
  Future<void> refusePasskey(String rpId, String credentialId) async {
    _refusedPasskeys.add(credentialId);
    final held = liveItems(state.allPasskeys).where((passkey) => passkey.rpId == rpId && passkey.credentialId == credentialId);
    for (final passkey in held.toList()) {
      await deletePasskey(passkey);
    }
  }

  /// Adds the passkeys of [list] the vault doesn't hold yet, by credential
  /// id, in one save, without a toast. Returns how many it added, or null
  /// when the save failed and nothing changed.
  Future<int?> addPasskeys(List<Passkey> list) async {
    final session = state.session;
    if (session == null) return null;
    final held = {for (final passkey in liveItems(state.allPasskeys)) passkey.credentialId};
    final fresh = [
      for (final passkey in list)
        if (!_refusedPasskeys.contains(passkey.credentialId) && held.add(passkey.credentialId))
          passkey.copyWith(addedAt: passkey.addedAt == 0 ? _now : passkey.addedAt, updatedAt: unset),
    ];
    if (fresh.isEmpty) return 0;
    final previous = state.allPasskeys;
    final next = _stamp(addingImported(previous, fresh, at: _now), previous);
    state = state.copyWith(passkeys: next);
    _bump();
    try {
      await _store.savePasskeys(next, session);
    } catch (_) {
      if (identical(state.session, session)) _takeBack(_passkeys, previous, next);
      return null;
    }
    return fresh.length;
  }

  /// Saves an edited passkey; on failure the list goes back as it was, and false.
  Future<bool> updatePasskey(Passkey passkey, {Passkey? from, Passkey? opened, CollectionPick? collection}) =>
      _updateItem(_passkeys, passkey, from: from, opened: opened, collection: collection);

  /// Moves a passkey to the Trash, with Undo in the toast for a few seconds.
  Future<void> deletePasskey(Passkey passkey) => _trashItem(_passkeys, passkey);

  /// The keys of an import into the list in one save: each the vault does
  /// not hold is added, and each PGP key it holds is combined with the
  /// imported copy (see [imported]); throws when the save fails, leaving
  /// the list as it was.
  Future<void> _importKeys(List<VaultKey> keys, VaultSession session) async {
    if (keys.isEmpty) return;
    // Combining two copies of a key takes a while: worked out again while the list changed under it, so that nothing which
    // came meanwhile is written over
    var list = state.allKeys;
    var next = await _withImported(list, keys);
    while (identical(state.session, session) && !identical(state.allKeys, list)) {
      list = state.allKeys;
      next = await _withImported(list, keys);
    }
    if (!identical(state.session, session)) throw StateError('The vault locked before the keys were saved');
    if (next == null) return;
    final stamped = _stamp(next, list);
    state = _keys.write(state, stamped);
    _bump();
    try {
      await _keys.save(stamped, session);
    } catch (_) {
      if (identical(state.session, session)) _takeBack(_keys, list, stamped);
      rethrow;
    }
  }

  /// [list] with what importing [keys] makes of it (see [imported]), or null when they bring nothing new.
  Future<List<VaultKey>?> _withImported(List<VaultKey> list, List<VaultKey> keys) async {
    final next = [...list];
    final at = {for (final (i, key) in list.indexed) keyIdentity(key): i};
    var changed = false;
    for (final key in keys) {
      final identity = keyIdentity(key);
      final held = at[identity];
      // A key of a space the person may not change stays as it is
      if (held != null && !_mayWrite(next[held])) continue;
      if (held != null && next[held].isTrashed) {
        // The import brings a key in the Trash back: in its place when it is the same item, else beside it
        final restored = addingImported([next[held]], [key], at: _now);
        if (restored.length == 1) {
          next[held] = restored.single;
        } else {
          at[identity] = next.length;
          next.add(key);
        }
        changed = true;
      } else if (held == null) {
        at[identity] = next.length;
        next.add(key);
        changed = true;
      } else if (await combinedPgpKey(next[held], key) case final combined?) {
        next[held] = combined;
        changed = true;
      }
    }
    return changed ? next : null;
  }

  // ─── Accounts on a security key ────────────────────────────────────────────

  /// Saves [next] as what the vault remembers of the accounts on keys,
  /// stamping what changed. False, with the list as it was, when the save
  /// failed; true without saving when nothing changed.
  Future<bool> saveKeyAccounts(List<KeyAccount> given) async {
    final session = state.session;
    if (session == null) return false;
    final previous = state.allKeyAccounts;
    // A sheet's copy of an account is as old as the sheet: a link made since is kept
    final heldAccounts = {for (final account in previous) account.id: account};
    final next = [for (final account in given) _keepingLinks(account, heldAccounts[account.id])];
    final stamped = _stamp(next, previous);
    if (canonical([for (final a in stamped) a.toJson()]) == canonical([for (final a in previous) a.toJson()])) return true;
    // The accounts that go are no longer named by the items linked to them
    final keptIds = {for (final account in next) account.id};
    final removed = [
      for (final account in previous)
        if (!keptIds.contains(account.id)) account,
    ];
    if (removed.isNotEmpty) {
      // The accounts and the links to them go in one save of each list, all or none; the accounts that stay are saved with them
      _bump();
      try {
        await _removeEntries(session, removed, put: next);
      } catch (_) {
        return false;
      }
      return true;
    }
    state = state.copyWith(keyAccounts: stamped);
    _bump();
    try {
      await _store.saveKeyAccounts(stamped, session);
    } catch (_) {
      if (identical(state.session, session)) _takeBack(_keyAccounts, previous, stamped);
      return false;
    }
    return true;
  }

  /// Makes what the vault remembers of the key [device] equal to what the
  /// key [listed] (decision 4): a name not yet remembered becomes a new
  /// entry, a remembered name the key no longer lists is deleted, and a
  /// name on both keeps its id, tags and note. Names Yubico's apps hide
  /// are skipped, and other keys' entries are left alone. [keyName] is the
  /// key's name as it gave it at this read, if it gave one. Nothing is
  /// written when nothing changed. False when the save failed.
  Future<bool> reconcileKey(String device, String? keyName, List<KeyAccountSeen> listed) async {
    final held = {
      for (final account in state.allKeyAccounts)
        if (account.device == device) account.name: account,
    };
    final name = keyName ?? held.values.map((account) => account.keyName).nonNulls.firstOrNull;
    final now = _now;
    final seenNames = <String>{};
    final theirs = <KeyAccount>[];
    for (final seen in listed) {
      if (isHiddenOathName(seen.name) || !seenNames.add(seen.name)) continue;
      final parts = parseOathName(seen.name, timeBased: seen.type == KeyAccountType.totp);
      final before = held[seen.name];
      theirs.add(
        KeyAccount(
          id: before?.id ?? newUuid(),
          device: device,
          keyName: name,
          name: seen.name,
          issuer: parts.issuer,
          label: parts.label,
          period: parts.period,
          type: seen.type,
          algorithm: seen.algorithm,
          touch: seen.touch ?? before?.touch ?? false,
          tags: seen.tags ?? before?.tags,
          note: seen.note ?? before?.note,
          addedAt: before?.addedAt ?? now,
          updatedAt: before?.updatedAt,
          links: before?.links ?? const [],
          fields: seen.fields.isNotEmpty ? seen.fields : before?.fields ?? const [],
          extra: before?.extra ?? const {},
        ),
      );
    }
    // The key's entries keep their place in the list; new ones go last.
    final byId = {for (final account in theirs) account.id: account};
    final next = [
      for (final account in state.allKeyAccounts)
        if (account.device != device) account else ?byId.remove(account.id),
      ...byId.values,
    ];
    return saveKeyAccounts(next);
  }

  /// Saves the tags and note of an on-key account; nothing is sent to the
  /// key. False, with a toast, when the save failed.
  Future<bool> updateKeyAccount(KeyAccount updated) async {
    final saved = await saveKeyAccounts([for (final account in state.allKeyAccounts) account.id == updated.id ? updated : account]);
    if (!saved) _toast('keyCodes.snack.updateFailed', const {}, ToastSeverity.error);
    return saved;
  }

  /// Forgets one on-key account, once the key no longer holds it.
  Future<bool> removeKeyAccount(String id) => saveKeyAccounts([...state.allKeyAccounts.where((account) => account.id != id)]);

  /// Adds the on-key accounts of [list] the vault does not remember yet, by
  /// key and name, in one save. Returns how many it added, or null when
  /// the save failed.
  Future<int?> addKeyAccounts(List<KeyAccount> list) async {
    // One in the Trash is not held: an import brings the account back as a new one
    final held = {for (final account in liveItems(state.allKeyAccounts)) (account.device, account.name)};
    final fresh = [
      for (final account in list)
        if (account.device.isNotEmpty && account.name.isNotEmpty && held.add((account.device, account.name)))
          account.copyWith(id: newUuid(), addedAt: account.addedAt == 0 ? _now : account.addedAt, updatedAt: unset),
    ];
    if (fresh.isEmpty) return 0;
    return await saveKeyAccounts([...state.allKeyAccounts, ...fresh]) ? fresh.length : null;
  }

  /// Forgets the key [device] in this vault: its remembered accounts, their
  /// tags and notes, and what proves its password. Nothing is sent to the
  /// key, and other keys are left alone.
  Future<bool> forgetKey(String device) async {
    final saved = await saveKeyAccounts([...state.allKeyAccounts.where((account) => account.device != device)]);
    return await forgetKeyAccess(device) && saved;
  }

  /// What proves the code password of the key [device], when the person
  /// had it remembered on this phone; null otherwise.
  Future<Uint8List?> keyAccess(String device) async {
    final session = state.session;
    if (session == null) return null;
    try {
      return (await _store.loadKeyAccess(session))[device];
    } catch (_) {
      return null;
    }
  }

  /// Remembers [accessKey], never the password, for the key [device], in
  /// this vault on this phone only.
  Future<bool> rememberKeyAccess(String device, Uint8List accessKey) async {
    final session = state.session;
    if (session == null) return false;
    try {
      await _store.saveKeyAccess({...await _store.loadKeyAccess(session), device: accessKey}, session);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Drops what was remembered for the key [device]: its password changed,
  /// the key refused it, or the key was forgotten.
  Future<bool> forgetKeyAccess(String device) async {
    final session = state.session;
    if (session == null) return false;
    try {
      final access = await _store.loadKeyAccess(session);
      if (access.remove(device) != null) await _store.saveKeyAccess(access, session);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Adds [fresh] to [kind]'s list in one save, keeping when each was added; one whose id an item in the Trash has takes that item's
  /// place and brings it back ([addingImported]). Throws when the save fails, leaving the list as it was.
  Future<void> _addAll<T extends Trashable<T>>(_ItemList<T> kind, List<T> fresh, VaultSession session) async {
    if (fresh.isEmpty) return;
    final list = kind.read(state);
    // One held for a space the person may not change is left where it is, in the Trash or not
    final closed = {
      for (final item in list)
        if (!_mayWrite(item)) item.id,
    };
    final next = _stamp(addingImported(list, [...fresh.where((item) => !closed.contains(item.id))], at: _now), list);
    state = kind.write(state, next);
    _bump();
    try {
      await kind.save(next, session);
    } catch (_) {
      if (identical(state.session, session)) _takeBack(kind, list, next);
      rethrow;
    }
  }

  Future<bool> _addItem<T extends VaultEntry<T>>(_ItemList<T> kind, T item, {CollectionPick? collection}) async {
    final session = state.session;
    if (session == null) return false;
    if (ref.read(hiddenPasswordsProvider).writesNothingIn(item.spaceId)) {
      _toast('space.item.readOnly', const {}, ToastSeverity.error);
      return false;
    }
    if (collection != null && collection.space == item.spaceId) {
      if (_refusesWrite(item, pick: collection)) return false;
      if (!await _place(item.id, collection, session)) {
        if (identical(state.session, session)) _toast(kind.messages.addFailed, const {}, ToastSeverity.error);
        return false;
      }
    }
    final list = kind.read(state);
    final next = _stamp([...list, item], list);
    state = kind.write(state, next);
    _bump();
    try {
      await kind.save(next, session);
      _toast(kind.messages.added, {'name': kind.name(item)});
      return true;
    } catch (_) {
      // Only the new one goes: what else changed meanwhile stays
      if (identical(state.session, session)) _takeBack(kind, list, next);
      _toast(kind.messages.addFailed, const {}, ToastSeverity.error);
      return false;
    }
  }

  /// Saves [updated] in place of the item with its id. Its earlier versions are the vault's own ([_keepingHistory]), whatever the copy
  /// held, unless it is [restore]: a restored version sets the history itself. With [from], the copy a form opened on, only what
  /// the person changed since it gave [opened] goes over the vault's item ([rebasedEdit]). False, with a toast, when the vault no
  /// longer holds the item, so the form keeps what was typed. [followed] says [updated] has the id the item goes by already.
  Future<bool> _updateItem<T extends VaultEntry<T>>(
    _ItemList<T> kind,
    T updated, {
    bool restore = false,
    bool followed = false,
    T? from,
    T? opened,
    CollectionPick? collection,
  }) async {
    final session = state.session;
    if (session == null) return false;
    if (!followed) updated = _followed(updated, from: from);
    // A move: the server files go with the old item, and the new one is sent from this phone's copies
    final was = kind.read(state).firstWhereOrNull((item) => item.id == updated.id);
    if (was != null && (was.spaceId ?? '') != (updated.spaceId ?? '') && (from == null || from.spaceId != updated.spaceId)) {
      if (!await _bringFiles(was)) {
        _toast('space.item.moveNeedsFiles', const {}, ToastSeverity.error);
        return false;
      }
      if (state.session != session) return false;
    }
    final held = kind.read(state).firstWhereOrNull((item) => item.id == updated.id);
    if (!await _placeEdit(updated, held, collection, failed: kind.messages.updateFailed)) return false;
    final previous = kind.read(state);
    final before = previous.firstWhereOrNull((item) => item.id == updated.id);
    if (before == null) {
      _itemRemoved(kind, updated, session, offerCopy: !restore);
      return false;
    }
    // Both ends of a move between spaces: leaving one and entering another are each a write
    if (_refusesWrite(updated, pick: collection) || _refusesWrite(before)) return false;
    if (from != null) updated = rebasedEdit(original: from, opened: opened ?? from, edited: updated, current: before);
    // Another device may have moved the item to the Trash while the person had it open: saved in there, what they typed would
    // be seen by nobody and purged with it. A restored version is left where it is, the Trash's own page restores those
    final back = !restore && _inTrash(before);
    if (back) updated = _outOfTrash(updated);
    final next = _stamp([
      for (final item in previous) item.id == updated.id ? _keepingHistory(_keepingLinks(updated, item), item, restore) : item,
    ], previous);
    state = kind.write(state, next);
    _bump();
    try {
      await kind.save(next, session);
      if (back) _saidBroughtBack(kind.name(updated));
      await _afterMove(before, updated);
      return true;
    } catch (_) {
      if (identical(state.session, session)) _takeBack(kind, previous, next);
      _toast(kind.messages.updateFailed, const {}, ToastSeverity.error);
      return false;
    }
  }

  /// Records the collection [pick] a form chose for the one item [id] it saves, before the item is in the pick's space: a
  /// space puts an item it has no collection for in its first one, which more members may read. False when it can't be
  /// stored or the vault locked meanwhile: the item must not be saved then.
  Future<bool> _place(String id, CollectionPick pick, VaultSession session) async {
    try {
      await ref.read(syncProvider.notifier).placeInScope(pick.space, {id: pick.collection}, session);
    } catch (_) {
      return false;
    }
    if (!identical(state.session, session)) return false;
    // The rights are checked against it until a run reports the item; a moved space's chain reports under its UUID
    ref.read(hiddenPasswordsProvider.notifier).place(serverSpaceUuidOrNull(pick.space) ?? pick.space, {id: pick.collection});
    return true;
  }

  /// [_place] for a change of [held] into [updated], when the form picked a collection of the space [updated] goes to.
  /// Nothing is recorded for a change that is refused, or for an item the vault no longer holds. False, saying why, when
  /// the change must not be saved.
  Future<bool> _placeEdit(VaultEntry<Object?> updated, VaultEntry<Object?>? held, CollectionPick? pick, {required String failed}) async {
    final session = state.session;
    if (session == null) return false;
    if (pick == null || pick.space != updated.spaceId || held == null) return true;
    if (_refusesWrite(updated, pick: pick) || _refusesWrite(held)) return false;
    if (await _place(updated.id, pick, session)) return true;
    if (identical(state.session, session)) _toast(failed, const {}, ToastSeverity.error);
    return false;
  }

  /// Says that the change of an item which was in the Trash brought it back.
  void _saidBroughtBack(String name) => _toast('vault.snack.editedFromTrash', {'name': name}, ToastSeverity.info);

  /// Says that [held], which was to be added again, is in the Trash, and offers to take it out.
  void _offerRestore(VaultEntry<Object?> held, String messageId, String name) {
    final session = state.session;
    ref
        .read(toastsProvider.notifier)
        .show(
          _t(messageId, {'name': name}),
          severity: ToastSeverity.error,
          actionLabel: _t('trash.sheet.restore'),
          onAction: () => unawaited(restoreFromTrash([held.id], from: session)),
        );
  }

  /// Says that the vault no longer holds [item], whose change can't be saved: deleted on another device, or its space closed to
  /// this account. The person's own item can be saved again as a new one; a space's is not copied into the vault.
  void _itemRemoved<T extends VaultEntry<T>>(_ItemList<T> kind, T item, VaultSession session, {required bool offerCopy}) {
    final copy = offerCopy && (item.spaceId ?? '').isEmpty;
    ref
        .read(toastsProvider.notifier)
        .show(
          _t('vault.snack.itemRemoved'),
          severity: ToastSeverity.error,
          actionLabel: copy ? _t('vault.snack.saveAsNew') : null,
          onAction: copy
              ? () {
                  if (identical(state.session, session)) unawaited(_addItem(kind, _asNew(item)));
                }
              : null,
        );
  }

  /// [item] as a new one: a new id, added now.
  T _asNew<T extends VaultEntry<T>>(T item) {
    final json = item.toJson()
      ..remove('updatedAt')
      ..remove('trashedAt')
      ..['id'] = newUuid()
      ..['addedAt'] = _now;
    return mergeItemOf(mergeKindOf(item), json)! as T;
  }

  /// Makes version [index] (newest first) of the history of [entry] the item again (kemlock-core `restoreVersion`): what the item
  /// holds now goes among its versions, a login's password changes the usual way, and it syncs as any change. [entry] may be a
  /// sheet's older copy: the vault's own is restored. False, with the list as it was, when the item is not one the person may
  /// change, has no such version, or the save fails.
  Future<bool> restoreItemVersion(VaultEntry<Object?> entry, int index) {
    final held = _held(entry);
    if (!_mayWrite(held)) return Future.value(false);
    final now = _now;
    try {
      return switch (held) {
        final Login login => _updateItem(_logins, restoreVersion(login, index, now: now), restore: true),
        final SecureNote note => _updateItem(_notes, restoreVersion(note, index, now: now), restore: true),
        final PaymentCard card => _updateItem(_cards, restoreVersion(card, index, now: now), restore: true),
        final Identity identity => _updateItem(_identities, restoreVersion(identity, index, now: now), restore: true),
        final Contact contact => _updateItem(_contacts, restoreVersion(contact, index, now: now), restore: true),
        final VaultFile file => _updateItem(_files, restoreVersion(file, index, now: now), restore: true),
        _ => Future.value(false),
      };
    } on RangeError {
      return Future.value(false);
    }
  }

  /// Removes [removed], and the links the other items hold to it, in one go; a failed save puts everything back as it was.
  Future<void> _deleteItem<T extends VaultEntry<T>>(_ItemList<T> kind, T removed) async {
    final session = state.session;
    if (session == null) return;
    removed = _followed(removed);
    final index = kind.read(state).indexWhere((item) => item.id == removed.id);
    _bump();
    try {
      // The item and the links to it go in one save of each list, all or none
      final dropped = await _removeEntries(session, [removed]);
      ref
          .read(toastsProvider.notifier)
          .show(
            _t(kind.messages.removed, {'name': kind.name(removed)}),
            actionLabel: _t('app.undo'),
            onAction: () => unawaited(_restoreItem(kind, removed, index, session, relinked: dropped.ids)),
          );
    } catch (_) {
      _toast(kind.messages.removeFailed, const {}, ToastSeverity.error);
    }
  }

  /// Puts a just-removed item back where it was, stamped as just changed so
  /// it outlives the deletion sync may already have shared: in the vault it
  /// was removed [from] and no other, as [_restoreAccount]. The items [relinked]
  /// that named it name it again.
  Future<void> _restoreItem<T extends VaultEntry<T>>(
    _ItemList<T> kind,
    T item,
    int index,
    VaultSession from, {
    List<String> relinked = const [],
  }) async {
    final session = state.session;
    final list = kind.read(state);
    if (session == null || !identical(session, from) || list.any((other) => other.id == item.id)) return;
    final next = [...list]..insert(index < 0 ? list.length : index.clamp(0, list.length), item);
    final restored = _stamp(next, list);
    state = kind.write(state, restored);
    _bump();
    try {
      await kind.save(restored, session);
      await _relinkRestored(item, relinked);
    } catch (_) {
      if (identical(state.session, session)) _takeBack(kind, list, restored);
      _toast(kind.messages.addFailed, const {}, ToastSeverity.error);
    }
  }

  // The Trash (kemlock-core's docs/trash.md): an item is deleted by moving it there, and stays 30 days

  /// Moves [item] to the Trash, with Undo in the toast for a few seconds. The links to it stay, so a restore brings them back.
  Future<void> _trashItem<T extends Trashable<T>>(_ItemList<T> kind, T item) async {
    final session = state.session;
    if (session == null) return;
    final previous = kind.read(state);
    final id = _held(item).id;
    final held = previous.firstWhereOrNull((other) => other.id == id);
    if (held == null || held.isTrashed || _refusesWrite(held)) return;
    final trashed = held.movedToTrash(_now);
    final next = _stamp([for (final other in previous) other.id == held.id ? trashed : other], previous);
    state = kind.write(state, next);
    _bump();
    try {
      await kind.save(next, session);
      ref
          .read(toastsProvider.notifier)
          .show(
            _t(kind.messages.removed, {'name': kind.name(held)}),
            actionLabel: _t('app.undo'),
            onAction: () => unawaited(restoreFromTrash([held.id], from: session, quiet: true)),
          );
    } catch (_) {
      if (identical(state.session, session)) _takeBack(kind, previous, next);
      _toast(kind.messages.removeFailed, const {}, ToastSeverity.error);
    }
  }

  /// The entries of [ids] among the lists of [lists] (every kind that can be in the Trash), in the order the lists give them.
  List<VaultEntry<Object?>> _trashable(TrashLists lists, Set<String> ids) => [
    for (final entry in <VaultEntry<Object?>>[
      ...lists.logins,
      ...lists.cards,
      ...lists.identities,
      ...lists.notes,
      ...lists.keys,
      ...lists.passkeys,
      ...lists.files,
      ...lists.accounts,
      ...lists.backupServices,
      ...lists.contacts,
      ...lists.keyAccounts,
    ])
      if (ids.contains(entry.id)) entry,
  ];

  /// Takes the items of [ids] out of the Trash. In the vault it is called [from] and no other, when given: the Undo of a toast
  /// outlives a lock. Without [quiet] it says so in a toast. False, with the lists as they were, when a save fails.
  Future<bool> restoreFromTrash(Iterable<String> ids, {VaultSession? from, bool quiet = false}) async {
    final session = state.session;
    if (session == null || (from != null && !identical(session, from))) return false;
    final change = state.trash.restore(ids, _now);
    if (change.isEmpty) return true;
    // An item of a space the person may not change stays in the Trash, and is not counted as restored
    final restored = _trashable(change.lists, change.changed).where(_mayWrite).toList();
    // A contact whose person was saved again since stays in the Trash, so there is one contact for them
    final people = [...state.contacts];
    Contact? twin;
    restored.removeWhere((entry) {
      if (entry is! Contact) return false;
      final held = people.firstWhereOrNull((other) => _samePerson(other, entry));
      if (held == null) {
        people.add(entry);
        return false;
      }
      twin = held;
      return true;
    });
    if (twin case final held?) _toast('trash.snack.contactHeld', {'name': held.name}, ToastSeverity.info);
    if (restored.isEmpty) return twin == null;
    _bump();
    try {
      await _applyEntries(session, put: restored);
      if (!quiet && twin == null) _toast('trash.snack.restored', {'count': restored.length});
      return true;
    } catch (_) {
      _toast('trash.snack.restoreFailed', const {}, ToastSeverity.error);
      return false;
    }
  }

  /// Whether [a] and [b] are one person's contact: one key, by its fingerprint, as an import and the review of a key match them,
  /// or, where either has no key, one email and phone, as the duplicate check does.
  bool _samePerson(Contact a, Contact b) {
    if (a.hasKey && b.hasKey) {
      final fingerprint = contactKeyInfo(a)?.primary.fingerprintHex;
      return fingerprint != null && fingerprint == contactKeyInfo(b)?.primary.fingerprintHex;
    }
    final person = contactTagInput(a);
    return person != null && person == contactTagInput(b);
  }

  /// Deletes the items of [ids] that are in the Trash for good, and takes them out of the `links` of the entries that name them.
  /// False, with the lists as they were, when a save fails.
  Future<bool> deleteForever(Iterable<String> ids) {
    final session = state.session;
    if (session == null) return Future.value(false);
    return _removeFromTrash(session, state.trash.deleteForever(ids), 'trash.snack.deleted');
  }

  /// Deletes everything in the Trash for good.
  Future<bool> emptyTrash() {
    final session = state.session;
    if (session == null) return Future.value(false);
    return _removeFromTrash(session, state.trash.emptyTrash(), 'trash.snack.emptied');
  }

  /// Deletes what was trashed 30 days ago or more, in silence, since the server can't see which items are old. It is a change like any
  /// other, so sync carries the deletions to the other devices. The sync host runs it after a sync in which every scope went through,
  /// on what that sync merged, and at once for a vault that syncs nowhere; never on unlock before the sync: an item another device
  /// restored would be deleted here and the deletion would then beat the restore everywhere (TH-C1).
  Future<void> purgeTrash() async {
    final session = state.session;
    if (session == null) return;
    final change = state.trash.purgeExpired(_now);
    if (change.isEmpty || identical(session, _purgeFailedIn)) return;
    if (!await _removeFromTrash(session, change, null)) _purgeFailedIn = session;
  }

  /// The session whose purge could not be saved. A failed save counts as a change, which starts a sync, which purges again:
  /// it is left to the next unlock.
  VaultSession? _purgeFailedIn;

  Future<bool> _removeFromTrash(VaultSession session, TrashChange change, String? message) async {
    if (change.removed.isEmpty) return true;
    // An item of a space the person may not change stays where it is
    final removed = _trashable(state.trash, change.removed).where(_mayWrite).toList();
    if (removed.isEmpty) return true;
    _bump();
    try {
      await _removeEntries(session, removed);
      // The sync dates each deletion when the item was trashed, so a restore made elsewhere since outlives it
      ref.read(pendingDeletionsProvider).record({for (final item in removed) item.id: ?change.removedAt[item.id]});
      if (message != null) _toast(message, {'count': removed.length});
      return true;
    } catch (_) {
      _toast('trash.snack.deleteFailed', const {}, ToastSeverity.error);
      return false;
    }
  }

  // Links between items (docs/crypto.md, "Item bodies", `links`; the web vault's links.ts and relink.ts)

  /// [updated] with the links the vault [held] for it now. A sheet's copy of an item is as old as the sheet, and the Linked items
  /// section writes the vault, not that copy, so saving an edit from the copy must not take back a link made since. Links change
  /// only through [linkItems], [unlinkItems] and what deletes and merges items, never through an edit.
  T _keepingLinks<T extends VaultEntry<T>>(T updated, T? held) =>
      held == null || const ListEquality<ItemLink>().equals(held.links, updated.links) ? updated : updated.withLinks(held.links);

  /// [updated] holding the earlier versions the vault [held] for it now. A sheet's copy of an item is as old as the sheet: a sync may
  /// have added versions since (another device's edit, a conflict), and a copy that carries its older `history` among its unknown
  /// keys would pass for a restore and take them back (kemlock-core's `keepingChange` leaves a save that sets `history` alone).
  /// Only [restoreItemVersion] sets the history, as [restore].
  ///
  /// An item the person puts into a shared space it was not in goes without its versions: every member of the space could read the
  /// secrets it had before (kemlock-core's `movedIntoSpace`, which this is for a copy already in its new space).
  T _keepingHistory<T extends VaultEntry<T>>(T updated, T? held, bool restore) {
    if (held != null && (updated.spaceId ?? '').isNotEmpty && updated.spaceId != held.spaceId) {
      return withoutHistory(updated);
    }
    if (restore || held == null || const ListEquality<ItemVersion>().equals(versionsOf(held), versionsOf(updated))) return updated;
    return withVersions(updated, versionsOf(held));
  }

  /// After [updated] moved between the vault and a space or between spaces (its `spaceId` is not what [before] had): an item
  /// whose id the server would refuse from the new owner gets a new one ([giveNewIds]). For any other, the entries that named
  /// it by the item id it had name it by the one it has now: an id that is not a UUID is made into an item id for its owner,
  /// the account or the space, so it changes with the move. A save that fails leaves one-way links, which the item sheet
  /// offers to mend.
  Future<void> _afterMove(VaultEntry<Object?>? before, VaultEntry<Object?> updated) async {
    if (before == null || (before.spaceId ?? '') == (updated.spaceId ?? '')) return;
    if (needsNewIdToMove(updated.id)) {
      await giveNewIds([updated.id]);
      return;
    }
    final account = _linkAccount;
    final oldLinkId = linkIdOf(before, account: account);
    final newLinkId = linkIdOf(updated, account: account);
    if (oldLinkId == newLinkId) return;
    List<VaultEntry<Object?>> renamed() => relinkedAfterMove(state.lists, oldLinkId: oldLinkId, newLinkId: newLinkId, now: _now);
    final edits = [
      for (final other in renamed())
        if (_mayWrite(other))
          _Edit(other, (held) => renamed().firstWhereOrNull((next) => next.runtimeType == held.runtimeType && next.id == held.id) ?? held),
    ];
    await _saveEdits(edits);
  }

  /// The vault's Klavidor Server account as an owner, for the `account:` of the core's link functions; null when the vault
  /// does not sync to a server.
  Owner? get _linkAccount => ref.read(linkAccountProvider);

  /// Takes [entry], whose space is gone (`HiddenPasswords.spaceGone`), back to the person's own items. False when its space
  /// is not gone or the save failed.
  Future<bool> moveToJustMe(VaultEntry<Object?> entry) async {
    final held = _held(entry);
    final space = held.spaceId;
    final session = state.session;
    if (space == null || session == null || !ref.read(hiddenPasswordsProvider).spaceGone(space)) return false;
    VaultEntry<Object?> home(VaultEntry<Object?> item) =>
        mergeItemOf(mergeKindOf(item), item.toJson()..remove('spaceId'))! as VaultEntry<Object?>;
    // Its files too, where they can still be had; the space keeps its own, so nothing is lost when they can't
    await _bringFiles(held);
    if (state.session != session) return false;
    // A sync under way read the scope before it is started over, so it is dropped
    markChanged();
    // Before the item leaves: the space must not read it as deleted if it is listed again
    var restarted = true;
    try {
      await ref.read(syncProvider.notifier).restartScope(space, session);
    } catch (_) {
      restarted = false;
    }
    if (!restarted || !await _saveEdits([_Edit(held, home)])) {
      _toast('space.item.moveHomeFailed', const {}, ToastSeverity.error);
      return false;
    }
    await _afterMove(held, _moved(held));
    return true;
  }

  /// Gives the items with the ids [ids] a new one, for a move the person makes: the server holds the old id as the owner's
  /// the item leaves, and would refuse it from the next (a move gives only those [needsNewIdToMove]). The old id is deleted
  /// where it was, as any deletion; links, codes, files, the collection a space has it in and what this device keeps by id
  /// follow. False when the change could not be saved.
  Future<bool> giveNewIds(Iterable<String> ids) => renameIds({for (final id in ids) id: newUuid()});

  /// Gives new ids to the entries whose ids a server refused, [refused] by the owner of the scope that sent them: the id
  /// every device that sees the refusal makes (`kmRefusedIds`), so that two of them make one item and not a copy each.
  /// [copyKey] (`KmHost.copyKey`) makes the id of a copy that is kept apart. Where there is none, nothing is renamed and the
  /// answer is false, so a later run tries again.
  Future<bool> renewRefused(Map<Owner, Set<String>> refused, Future<Uint8List?> Function() copyKey) async {
    final session = state.session;
    final Uint8List? secret;
    try {
      secret = await copyKey();
    } catch (_) {
      return false;
    }
    if (secret == null) return false;
    try {
      // Locked, or another vault, while the key was read
      if (session == null || !identical(state.session, session)) return false;
      return await renameIds({
        for (final MapEntry(key: owner, value: ids) in refused.entries) ...kmRefusedIds(state.lists, ids, owner, copyKey: secret),
      });
    } finally {
      secret.fillRange(0, secret.length, 0);
    }
  }

  /// [giveNewIds] with the new ids already chosen, old to new: a move of the vault or of a space to the server picks them.
  /// The one place an item's id changes. An id the vault doesn't hold is left out.
  Future<bool> renameIds(Map<String, String> newIds) {
    final session = state.session;
    if (session == null) return Future.value(false);
    return _renamingInTurn(() => _renameIds(newIds, session));
  }

  /// The last change of ids asked for: each waits for the one before, so only one is written down as unfinished.
  Future<void>? _renamings;

  Future<bool> _renamingInTurn(Future<bool> Function() run) {
    final before = _renamings;
    final done = before == null ? run() : before.then((_) => run());
    _renamings = done.then<void>((_) {}, onError: (Object _) {});
    return done;
  }

  Future<bool> _renameIds(Map<String, String> newIds, VaultSession session) async {
    if (!identical(state.session, session)) return false;
    // One that stopped halfway, on a write that failed, is finished first
    final unfinished = await _store
        .loadEncryptedValue(keyPendingRenames, session)
        .then<Object?>((value) => value, onError: (Object _) => null);
    if (!await _finishRenames(unfinished, session)) return false;
    final held = {for (final entry in entriesOf(state.lists)) entry.id};
    final renamed = {
      for (final MapEntry(:key, :value) in newIds.entries)
        if (held.contains(key)) key: value,
    };
    if (renamed.isEmpty) return true;
    return _rename((
      ids: renamed,
      spaces: {
        for (final entry in entriesOf(state.lists))
          if (renamed.containsKey(entry.id)) entry.id: entry.spaceId ?? '',
      },
      closed: {
        for (final entry in entriesOf(state.lists))
          if (!_mayWrite(entry)) entry.id,
      },
    ), session);
  }

  /// Finishes the change of ids [stored] holds under [keyPendingRenames], which did not reach every list. An old id that is
  /// an entry of another space by now is that entry's, and is left to it.
  Future<bool> _finishRenames(Object? stored, VaultSession session) async {
    final renaming = _renamingOf(stored);
    if (renaming == null) return true;
    if (!identical(state.session, session)) return false;
    final others = {
      for (final entry in entriesOf(state.lists))
        if (renaming.ids.containsKey(entry.id) && (entry.spaceId ?? '') != renaming.spaces[entry.id]) entry.id,
    };
    final ids = {
      for (final MapEntry(:key, :value) in renaming.ids.entries)
        if (!others.contains(key)) key: value,
    };
    if (ids.isEmpty) {
      _store.removeEncryptedValue(keyPendingRenames);
      return true;
    }
    return _rename((ids: ids, spaces: renaming.spaces, closed: renaming.closed), session);
  }

  /// Gives the entries their new ids, as [renaming] says, but for those the lists can't take (`renamesMade`): such an entry
  /// keeps its old id, and nothing kept by id follows it. The lists are saved one after another, so [keyPendingRenames] holds
  /// the change until every one is.
  Future<bool> _rename(_Renaming renaming, VaultSession session) async {
    // A sync under way read the old ids, so it is dropped
    markChanged();
    var renamed = const <String, String>{};
    var saved = false;
    try {
      final here = await _serverFilesHere(renaming.ids.keys.toSet());
      // Judged over the lists as the change is to be applied to them, their files unnamed
      renamed = renamesMade(_unnamingFiles(state.lists, renaming.ids.keys.toSet(), here), renaming.ids);
      if (renamed.isEmpty) {
        _store.removeEncryptedValue(keyPendingRenames);
        return true;
      }
      await _store.saveEncryptedValue(keyPendingRenames, {
        'ids': renamed,
        'spaces': renaming.spaces,
        'closed': [...renaming.closed],
      }, session);
      // Before the items change their ids, so no run finds a new one without its collection and puts it in the space's first
      await ref.read(syncProvider.notifier).renameInScopes(renamed, session);
      ref.read(hiddenPasswordsProvider.notifier).follow(renamed);
      saved = await applyChange((lists) {
        final unnamed = _unnamingFiles(lists, renamed.keys.toSet(), here);
        // What is kept by id below follows what these lists took
        renamed = renamesMade(unnamed, renamed);
        return withNewIds(unnamed, renamed, mayWrite: (entry) => !renaming.closed.contains(entry.id));
      });
    } catch (_) {
      // Answered below
    }
    if (!saved) return false;
    _store.removeEncryptedValue(keyPendingRenames);
    // Told before the screen is drawn again: what is open by an old id finds its item
    ref.read(newIdsProvider.notifier).add(renamed);
    final vaultId = state.vault.id;
    // Both watch this controller, so they are read from the container: read through [ref], it would depend on itself
    _followUp(() => ref.container.read(lastUsedProvider.notifier).follow());
    // What the device keeps by id elsewhere: the remembered autofill picks, "not duplicates" and the merges to undo
    _followUp(() => ref.read(autofillPlatformProvider).renameIds(vaultId, renamed));
    _followUp(() => followIdsInDuplicates(_store, session, renamed));
    _followUp(() => ref.container.read(localHealthIgnoreProvider.notifier).follow());
    return true;
  }

  /// Runs [step], which follows a change already saved: one that fails stops none of the others.
  void _followUp(Future<void> Function() step) => unawaited(Future.sync(step).catchError((Object _) {}));

  /// Before the WebDAV space [space] moves to the server: an item of it that the server holds, or held, as another owner's (the
  /// vault's own or another space's) would be refused from this space, so it gets a new id. False when the change could not be
  /// saved, or there is no [copyKey] ([renewRefused]) to make the new ids with.
  Future<bool> renewForMove(String space, Future<Uint8List?> Function() copyKey) async {
    final session = state.session;
    if (session == null) return false;
    final ids = {
      for (final entry in entriesOf(state.lists))
        if (entry.spaceId == space && needsNewIdToMove(entry.id)) entry.id,
    };
    if (ids.isEmpty) return true;
    final held = <String>{};
    final target = serverSpaceUuidOrNull(space);
    for (final key in [
      keyKemlockCache,
      for (final other in ref.read(syncProvider).settings?.spaces ?? const <Space>[])
        if (serverSpaceUuidOrNull(other.id) case final uuid? when uuid != target) kmSpaceCacheKey(uuid),
    ]) {
      try {
        final cache = KmCache.fromJson(await _store.loadEncryptedValue(key, session));
        held.addAll([
          for (final id in ids)
            if (cache.items[id]?.foreign == false || cache.deleted.revisionOf(uuidBytes(id)) != null) id,
        ]);
      } on SessionWipedError {
        return false;
      } catch (_) {
        // A cache that won't open says nothing: the run after the move names what the server refuses
      }
    }
    // The server would refuse these from the space, so they get the ids a refusal would give them
    return target == null || held.isEmpty ? giveNewIds(held) : renewRefused({Owner.space(target): held}, copyKey);
  }

  /// Fetches the server files of [entry] this phone lacks, as the owner it has now keeps them: a new item can't name the old
  /// item's. False when one can't be had.
  Future<bool> _bringFiles(VaultEntry<Object?> entry) async {
    final files = switch (entry) {
      SecureNote() => entry.files,
      VaultFile() => [entry.file],
      _ => const <NoteAttachment>[],
    };
    final store = ref.read(attachmentStoreProvider);
    final vaultId = state.vault.id;
    Future<bool> here() async {
      for (final file in files) {
        if (kmServerFileId(file) != null && !await store.exists(vaultId, file.id)) return false;
      }
      return true;
    }

    if (await here()) return true;
    // The host watches this controller, so it is read from the container
    final host = ref.container.read(kemlockHostProvider);
    final target = ref.read(syncProvider).settings?.kemlock;
    final space = serverSpaceUuidOrNull(entry.spaceId ?? '');
    final owner = (entry.spaceId ?? '').isEmpty ? _linkAccount : (space == null ? null : Owner.space(space));
    if (host == null || target == null || owner == null) return false;
    try {
      await host.withAccount(
        target,
        (connection, _) => KmFiles(store: VaultKmFiles(store, vaultId), connection: connection, server: connection.server).download(
          SyncDoc(notes: [if (entry is SecureNote) entry], files: [if (entry is VaultFile) entry]),
          itemIdOf: (id) => kmItemId(id, owner),
        ),
      );
    } catch (_) {
      return false;
    }
    return here();
  }

  /// The ids of the files of the items with an id in [ids] that name a server file and whose bytes this phone has. The server
  /// file goes with the old item, so such a file is sent again from here; one never fetched keeps naming it.
  Future<Set<String>> _serverFilesHere(Set<String> ids) async {
    final store = ref.read(attachmentStoreProvider);
    final vaultId = state.vault.id;
    final named = [
      for (final note in state.lists.notes)
        if (ids.contains(note.id)) ...note.files,
      for (final item in state.lists.files)
        if (ids.contains(item.id)) item.file,
    ];
    return {
      for (final file in named)
        if (kmServerFileId(file) != null && await store.exists(vaultId, file.id)) file.id,
    };
  }

  /// [lists] with the files in [here] of the items with an id in [ids] naming no server file.
  Lists _unnamingFiles(Lists lists, Set<String> ids, Set<String> here) {
    if (here.isEmpty) return lists;
    NoteAttachment own(NoteAttachment file) => here.contains(file.id) ? kmUnnamedFile(file) : file;
    return Lists(
      accounts: lists.accounts,
      backupServices: lists.backupServices,
      keys: lists.keys,
      notes: [
        for (final note in lists.notes)
          ids.contains(note.id) && note.files.isNotEmpty ? note.copyWith(attachments: [for (final file in note.files) own(file)]) : note,
      ],
      passkeys: lists.passkeys,
      keyAccounts: lists.keyAccounts,
      contacts: lists.contacts,
      logins: lists.logins,
      cards: lists.cards,
      identities: lists.identities,
      files: [for (final item in lists.files) ids.contains(item.id) ? item.copyWith(file: own(item.file)) : item],
      settings: lists.settings,
    );
  }

  /// [item] under the id it goes by now: a sheet may save a copy it took before the item got a new one. [from] is the copy a
  /// form opened on, whose space tells which item it is when the old id is an entry again.
  T _followed<T extends VaultEntry<T>>(T item, {T? from}) {
    final newIds = ref.read(newIdsProvider.notifier);
    final id = from != null && from.id == item.id ? newIds.currentOf(from) : newIds.currentOf(item);
    if (id == item.id) return item;
    return mergeItemOf(mergeKindOf(item), {...item.toJson(), 'id': id})! as T;
  }

  /// Makes the entries of [space] with an id in [ids] the person's own, before the space's entries are taken off this
  /// phone: they never reached the space, so this is their only copy. False when the save failed.
  Future<bool> keepAtHome(String space, Set<String> ids) async {
    final held = [
      for (final entry in entriesOf(state.lists))
        if (entry.spaceId == space && ids.contains(entry.id)) entry,
    ];
    VaultEntry<Object?> home(VaultEntry<Object?> item) =>
        mergeItemOf(mergeKindOf(item), item.toJson()..remove('spaceId'))! as VaultEntry<Object?>;
    if (!await _saveEdits([for (final entry in held) _Edit(entry, home)])) return false;
    // All the new ids in one save
    await giveNewIds([
      for (final entry in held)
        if (needsNewIdToMove(entry.id)) entry.id,
    ]);
    for (final entry in held) {
      if (!needsNewIdToMove(entry.id)) await _afterMove(entry, _moved(entry));
    }
    return true;
  }

  /// Whether the person may change [entry]: always for the vault's own, by the verified chain for an entry of a space.
  bool _mayWrite(VaultEntry<Object?> entry) => ref.read(hiddenPasswordsProvider).canEdit(entry);

  /// [HiddenPasswords.refusesWrite] for [entry], saying so when it does.
  bool _refusesWrite(VaultEntry<Object?> entry, {CollectionPick? pick}) {
    if (!ref.read(hiddenPasswordsProvider).refusesWrite(entry, pick: pick)) return false;
    _toast('space.item.readOnly', const {}, ToastSeverity.error);
    return true;
  }

  /// The entry the vault holds as [entry] now, of its kind and id; [entry] itself when the vault does not hold it.
  VaultEntry<Object?> _held(VaultEntry<Object?> entry) => _entryAt(entry, ref.read(newIdsProvider.notifier).currentOf(entry));

  /// [entry] as the vault holds it after a move saved under its own id. The copy from before the move says nothing of which
  /// item is meant, so no old id is followed.
  VaultEntry<Object?> _moved(VaultEntry<Object?> entry) => _entryAt(entry, entry.id);

  VaultEntry<Object?> _entryAt(VaultEntry<Object?> entry, String id) =>
      entriesOf(state.lists).firstWhereOrNull((other) => other.runtimeType == entry.runtimeType && other.id == id) ?? entry;

  /// The entries of [put] by their kind, each list in order.
  Map<Type, List<Object>> _byKind(Iterable<VaultEntry<Object?>> entries) {
    final kinds = <Type, List<Object>>{};
    for (final entry in entries) {
      kinds.putIfAbsent(entry.runtimeType, () => []).add(entry);
    }
    return kinds;
  }

  /// [_applyKind] for entries of any kind: each kind's list saved once with [put] in it, [remove] out of it and [edits] done to
  /// the entries it holds when it is saved. All or none: when a save fails the entries changed by the saves before it go back as
  /// they were (the others are left as they are now) and the error goes on. Gives a step that puts the changed entries back.
  Future<Future<void> Function()> _applyEntries(
    VaultSession session, {
    Iterable<VaultEntry<Object?>> put = const [],
    Iterable<VaultEntry<Object?>> remove = const [],
    Iterable<_Edit> edits = const [],
  }) async {
    final putting = _byKind(put);
    final removing = _byKind(remove);
    final editing = <Type, List<_Edit>>{};
    for (final edit in edits) {
      editing.putIfAbsent(edit.entry.runtimeType, () => []).add(edit);
    }
    final undo = <Future<void> Function()>[];
    try {
      for (final kind in {...putting.keys, ...removing.keys, ...editing.keys}) {
        undo.add(
          await _applyKind(session, put: putting[kind] ?? const [], remove: removing[kind] ?? const [], edits: editing[kind] ?? const []),
        );
      }
    } catch (_) {
      for (final step in undo.reversed) {
        try {
          await step();
        } catch (_) {
          // Best effort: the error that stopped this is the one that goes on
        }
      }
      rethrow;
    }
    return () async {
      for (final step in undo.reversed) {
        await step();
      }
    };
  }

  /// Saves [put], each replacing the entry with its id in its own list, and takes [remove] out of theirs, whatever the kinds,
  /// one save per list and the changed ones stamped as just changed. All or none: false, with the lists as they were, when a
  /// save fails. Sync follows, as after any change.
  Future<bool> saveEntries(List<VaultEntry<Object?>> put, {List<VaultEntry<Object?>> remove = const []}) async {
    final session = state.session;
    if (session == null) return false;
    if (put.isEmpty && remove.isEmpty) return true;
    _bump();
    try {
      await _applyEntries(session, put: put, remove: remove);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// [saveEntries] for changes made to the entries as the vault holds them when each list is saved, so a change that lands
  /// between two saves is not undone by the second.
  Future<bool> _saveEdits(List<_Edit> edits) async {
    final session = state.session;
    if (session == null) return false;
    if (edits.isEmpty) return true;
    _bump();
    try {
      await _applyEntries(session, edits: edits);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Links [a] and [b] to each other, which writes both items; an end that names the other already is left as it is, so
  /// this also writes the missing end of a link that only one end names. False, with a toast, when the person may not change
  /// both, a save failed, or there was nothing to write.
  Future<bool> linkItems(VaultEntry<Object?> a, VaultEntry<Object?> b) {
    final first = _held(a);
    final second = _held(b);
    final linked = linkEntries(first, second, now: _now, account: _linkAccount);
    if (identical(linked.a, first) && identical(linked.b, second)) {
      // Nothing to write: they are linked already, or one has no item id yet. Say so rather than look as if it worked
      _toast('links.snack.nothing', const {}, ToastSeverity.error);
      return Future.value(false);
    }
    return _saveLinked(first, second, linked, (x, y) => linkEntries(x, y, now: _now, account: _linkAccount));
  }

  /// Unlinks [a] and [b]: both items lose the other, and the code's `linkedLoginId` or the login's `accountId` that tied them
  /// is cleared. False, with a toast, when the person may not change both, or a save failed.
  Future<bool> unlinkItems(VaultEntry<Object?> a, VaultEntry<Object?> b) {
    final first = _held(a);
    final second = _held(b);
    final unlinked = unlinkEntries(first, second, now: _now, account: _linkAccount);
    return _saveLinked(first, second, unlinked, (x, y) => unlinkEntries(x, y, now: _now, account: _linkAccount));
  }

  /// Saves what a link or an unlink changed of [first] and [second] ([changed], what the core made of them), both together. Each
  /// end is changed as the vault holds it when its list is saved, by [make] on the two as they are then.
  Future<bool> _saveLinked(
    VaultEntry<Object?> first,
    VaultEntry<Object?> second,
    ({VaultEntry<Object?> a, VaultEntry<Object?> b}) changed,
    ({VaultEntry<Object?> a, VaultEntry<Object?> b}) Function(VaultEntry<Object?> a, VaultEntry<Object?> b) make,
  ) async {
    final edits = [
      if (!identical(first, changed.a)) _Edit(first, (held) => make(held, _held(second)).a),
      if (!identical(second, changed.b)) _Edit(second, (held) => make(_held(first), held).b),
    ];
    if (edits.isEmpty) return true;
    if ([if (!identical(first, changed.a)) changed.a, if (!identical(second, changed.b)) changed.b].any((entry) => !_mayWrite(entry))) {
      _toast('links.snack.readOnly', const {}, ToastSeverity.error);
      return false;
    }
    final saved = await _saveEdits(edits);
    if (!saved) _toast('links.snack.failed', const {}, ToastSeverity.error);
    return saved;
  }

  /// The names that stand for [removed] in a link: their ids and their item ids.
  Set<String> _linkNamesOf(List<VaultEntry<Object?>> removed) {
    final account = _linkAccount;
    return {
      for (final entry in removed) ...{entry.id.toLowerCase(), linkIdOf(entry, account: account).toLowerCase()},
    };
  }

  /// [entry] without the [names] in its links.
  VaultEntry<Object?> _withoutNames(VaultEntry<Object?> entry, Set<String> names) {
    var links = entry.links;
    for (final name in names) {
      links = links.removing(name);
    }
    return entry.withLinks(links) as VaultEntry<Object?>;
  }

  /// The entries that name one of [removed], from the core's `droppedLinksTo`: the ones the person may change, and that are not
  /// going themselves.
  List<VaultEntry<Object?>> _linkedTo(List<VaultEntry<Object?>> removed) {
    final going = {for (final entry in removed) (entry.runtimeType, entry.id)};
    final found = <(Type, String), VaultEntry<Object?>>{};
    for (final entry in removed) {
      for (final other in droppedLinksTo(state.lists, entry, now: _now, account: _linkAccount)) {
        final key = (other.runtimeType, other.id);
        if (!going.contains(key) && _mayWrite(other)) found[key] = other;
      }
    }
    return found.values.toList();
  }

  /// [held] without the links to [removed], as the core's `droppedLinksTo` makes it; [held] as it is when none was named.
  VaultEntry<Object?> _droppingLinksTo(VaultEntry<Object?> held, List<VaultEntry<Object?>> removed) {
    VaultEntry<Object?>? dropped;
    for (final entry in removed) {
      final result = droppedLinksTo(
        state.lists,
        entry,
        now: _now,
        account: _linkAccount,
      ).firstWhereOrNull((other) => other.runtimeType == held.runtimeType && other.id == held.id);
      if (result == null) continue;
      // What another removed entry named too is taken out of the result, as the core made it for one entry at a time
      dropped = dropped == null ? result : _withoutNames(dropped, _linkNamesOf([entry]));
    }
    return dropped ?? held;
  }

  /// Removes [removed] from their lists, with [put] saved beside them, and takes them out of the `links` of the entries that
  /// name them, all in one save of each list: all or none, and a failed save puts the changed entries back and throws. Gives the
  /// step that puts them back as they were, and the ids of the entries that named them.
  Future<_DroppedLinks> _removeEntries(
    VaultSession session,
    List<VaultEntry<Object?>> removed, {
    Iterable<VaultEntry<Object?>> put = const [],
  }) async {
    final others = _linkedTo(removed);
    final edits = [for (final other in others) _Edit(other, (held) => _droppingLinksTo(held, removed))];
    final undo = await _applyEntries(session, put: put, remove: removed, edits: edits);
    return _DroppedLinks(undo, [for (final other in others) other.id]);
  }

  /// After Undo put [restored] back: the entries of [ids], which named it before it was removed, name it again, as far as
  /// they are still there and the person may change them. A save that fails leaves them one-way links, which the item sheet
  /// offers to mend.
  Future<void> _relinkRestored(VaultEntry<Object?> restored, List<String> ids) async {
    if (ids.isEmpty) return;
    final held = entriesOf(state.lists);
    final edits = <_Edit>[];
    for (final id in ids) {
      final other = held.firstWhereOrNull((entry) => entry.id == id);
      if (other == null || !_mayWrite(other)) continue;
      edits.add(_Edit(other, (current) => linkEntries(restored, current, now: _now, account: _linkAccount).b));
    }
    await _saveEdits(edits);
  }

  // Duplicate cleaner (the add-duplicate-cleaner plan, tasks group 6)

  late final _accounts = _ItemList<OtpAccount>(
    read: (state) => state.allAccounts,
    write: (state, accounts) => state.copyWith(accounts: accounts),
    save: (accounts, session) => _store.saveAccounts(accounts, session),
    name: _displayName,
    messages: const _ItemMessages(
      added: 'app.snack.accountAdded',
      addFailed: 'app.snack.accountAddFailed',
      updateFailed: 'app.snack.accountUpdateFailed',
      removed: 'app.snack.accountRemoved',
      removeFailed: 'app.snack.accountRemoveFailed',
    ),
  );

  late final _services = _ItemList<BackupService>(
    read: (state) => state.allBackupServices,
    write: (state, services) => state.copyWith(backupServices: services),
    save: (services, session) => _store.saveBackupServices(services, session),
    name: (service) => service.serviceName,
    messages: const _ItemMessages(
      added: 'app.snack.backupSaved',
      addFailed: 'app.snack.backupSaveFailed',
      updateFailed: 'app.snack.backupUpdateFailed',
      removed: 'app.snack.backupDeleted',
      removeFailed: 'app.snack.backupDeleteFailed',
    ),
  );

  /// Puts [put] into [kind]'s list (each replaces the item with its id, or joins at the end), takes [remove] out and does
  /// [edits] to the items it holds, in one save, the changed ones stamped as just changed. An edit is made to the item as the list
  /// holds it when this runs, so a change that landed since the edit was planned is kept. On a failed save the changed items go
  /// back as they were and the error goes on. Gives a step that puts the changed items back as they were, leaving the others.
  Future<Future<void> Function()> _applyMerge<T extends VaultEntry<T>>(
    _ItemList<T> kind,
    VaultSession session, {
    List<T> put = const [],
    List<T> remove = const [],
    List<_Edit> edits = const [],
    int? at,
  }) async {
    final before = kind.read(state);
    final putting = {for (final item in put) item.id: item};
    final removing = {for (final item in remove) item.id};
    final editing = {for (final edit in edits) edit.entry.id: edit.change};
    final held = {for (final item in before) item.id};
    final next = _stamp(
      [
        for (final item in before)
          if (!removing.contains(item.id))
            if (editing[item.id] case final change?) change(putting[item.id] ?? item) as T else putting[item.id] ?? item,
        for (final item in put)
          if (!held.contains(item.id)) item,
      ],
      before,
      at: at,
    );
    // Counted with each write, not once before the first: a sync that read the lists between two saves of one operation
    // would otherwise see nothing move, and write them back over the later one
    state = kind.write(state, next);
    _bump();
    try {
      await kind.save(next, session);
    } catch (_) {
      // Locked meanwhile: the items don't go back into a vault that holds none
      if (identical(state.session, session)) _takeBack(kind, before, next);
      rethrow;
    }
    return () async {
      final back = takenBack(before, next, kind.read(state));
      if (identical(state.session, session)) {
        state = kind.write(state, back);
        _bump();
      }
      // Refused after a lock, whose key is wiped, so nothing is written then
      await kind.save(back, session);
    };
  }

  late final _keyAccounts = _ItemList<KeyAccount>(
    read: (state) => state.allKeyAccounts,
    write: (state, accounts) => state.copyWith(keyAccounts: accounts),
    save: (accounts, session) => _store.saveKeyAccounts(accounts, session),
    name: (account) => account.name,
    messages: const _ItemMessages(
      added: 'keyCodes.snack.updateFailed',
      addFailed: 'keyCodes.snack.updateFailed',
      updateFailed: 'keyCodes.snack.updateFailed',
      removed: 'keyCodes.snack.updateFailed',
      removeFailed: 'keyCodes.snack.updateFailed',
    ),
  );

  /// [_applyMerge] on the list of the kind of [put]'s items (or, with none, of [remove]'s or of [edits]'), which are all of one kind.
  Future<Future<void> Function()> _applyKind(
    VaultSession session, {
    required List<Object> put,
    List<Object> remove = const [],
    List<_Edit> edits = const [],
    int? at,
  }) {
    final first = put.isNotEmpty
        ? put.first
        : remove.isNotEmpty
        ? remove.first
        : edits.first.entry;
    return switch (first) {
      KeyAccount() => _applyMerge(
        _keyAccounts,
        session,
        put: put.cast<KeyAccount>(),
        remove: remove.cast<KeyAccount>(),
        edits: edits,
        at: at,
      ),
      OtpAccount() => _applyMerge(_accounts, session, put: put.cast<OtpAccount>(), remove: remove.cast<OtpAccount>(), edits: edits, at: at),
      BackupService() => _applyMerge(
        _services,
        session,
        put: put.cast<BackupService>(),
        remove: remove.cast<BackupService>(),
        edits: edits,
        at: at,
      ),
      SecureNote() => _applyMerge(_notes, session, put: put.cast<SecureNote>(), remove: remove.cast<SecureNote>(), edits: edits, at: at),
      Passkey() => _applyMerge(_passkeys, session, put: put.cast<Passkey>(), remove: remove.cast<Passkey>(), edits: edits, at: at),
      VaultKey() => _applyMerge(_keys, session, put: put.cast<VaultKey>(), remove: remove.cast<VaultKey>(), edits: edits, at: at),
      Contact() => _applyMerge(_contacts, session, put: put.cast<Contact>(), remove: remove.cast<Contact>(), edits: edits, at: at),
      Login() => _applyMerge(_logins, session, put: put.cast<Login>(), remove: remove.cast<Login>(), edits: edits, at: at),
      PaymentCard() => _applyMerge(_cards, session, put: put.cast<PaymentCard>(), remove: remove.cast<PaymentCard>(), edits: edits, at: at),
      Identity() => _applyMerge(_identities, session, put: put.cast<Identity>(), remove: remove.cast<Identity>(), edits: edits, at: at),
      VaultFile() => _applyMerge(_files, session, put: put.cast<VaultFile>(), remove: remove.cast<VaultFile>(), edits: edits, at: at),
      ReportSettings() => _applyMerge(
        _settings,
        session,
        put: put.cast<ReportSettings>(),
        remove: remove.cast<ReportSettings>(),
        edits: edits,
        at: at,
      ),
      _ => throw ArgumentError.value(first, 'put', 'is not an item a merge keeps'),
    };
  }

  static bool _inTrash(Object item) => item is Trashable && item.trashedAt != null;

  /// [item] taken out of the Trash, its change time left for the save to set; [item] as it is when it isn't in it.
  static T _outOfTrash<T extends Object>(T item) {
    final Object entry = item;
    return entry is Trashable && entry.trashedAt != null ? entry.withTrashedAt(null) as T : item;
  }

  /// [item], of any kind that goes to the Trash, moved there now.
  VaultEntry<Object?> _trashed(Object item) => switch (item) {
    final OtpAccount item => item.movedToTrash(_now),
    final BackupService item => item.movedToTrash(_now),
    final SecureNote item => item.movedToTrash(_now),
    final Passkey item => item.movedToTrash(_now),
    final VaultKey item => item.movedToTrash(_now),
    final Contact item => item.movedToTrash(_now),
    final Login item => item.movedToTrash(_now),
    final PaymentCard item => item.movedToTrash(_now),
    final Identity item => item.movedToTrash(_now),
    final VaultFile item => item.movedToTrash(_now),
    _ => throw ArgumentError.value(item, 'item', 'is not an item a merge removes'),
  };

  /// Merges a group of duplicates as [choices] say (design 6): writes the merge record first, then
  /// relinks the logins linked to a code that goes, moves the links of the items that go to the item that
  /// stays (and the items linked to them to it), then saves the item that stays with the picked
  /// fields and removes the others in one save of their list. Each list it touches goes back as it
  /// was when a save fails, and so does everything before it, so a failed merge leaves the vault as
  /// it was. True once it is done; the toast offers Undo.
  Future<bool> mergeDuplicates(MergeChoices choices) async {
    final session = state.session;
    if (session == null) return false;
    final gone = [for (final item in choices.removed) item.item];
    var merged = choices.merged(_now);
    // A subkey or a secret only a copy that goes holds stays with the key that is kept
    if (merged is VaultKey) merged = await keepingKeyHalves(merged, gone.whereType<VaultKey>());
    final goneIds = {for (final item in choices.removed) item.id};
    // The item that stays keeps the links the vault holds for it now, whatever the merge sheet was opened with
    final current = _held(merged as VaultEntry<Object?>);
    final result = current.links.isEmpty && merged.links.isEmpty ? merged : merged.withLinks(current.links) as VaultEntry<Object?>;
    final removedEntries = [for (final item in gone) item as VaultEntry<Object?>];
    // Sync sends no change of an item this account only views, so removing or changing one here would hold on this phone alone
    if (removedEntries.any((item) => !_mayWrite(_held(item))) ||
        (!_mayWrite(current) && canonical(result.toJson()) != canonical(current.toJson()))) {
      _toast('vault.snack.duplicatesMergeFailed', const {}, ToastSeverity.error);
      return false;
    }
    if (!await _hasTakenFiles(result, gone)) {
      _toast('vault.snack.mergeNeedsFiles', const {}, ToastSeverity.error);
      return false;
    }
    if (state.session != session) return false;
    // The items linked to the ones that go are linked to the one that stays, and a code's login too (the core's relinkForMerge)
    MergeRelink relinkOf() => relinkForMerge(
      state.lists,
      kept: result,
      removed: removedEntries,
      now: _now,
      account: _linkAccount,
      keptWritable: _mayWrite(result),
    );
    final relinked = relinkOf();
    // A login linked to a code that goes is linked to the code that stays
    final relink = result is OtpAccount
        ? [
            for (final login in state.allLogins)
              if (goneIds.contains(login.accountId)) login,
          ]
        : const <Login>[];
    // The date the item that stays is saved with. A change is dated after the copy it is made on, which can be past this clock,
    // and core's `planUndo` takes an item dated later than its merge's record for one edited since
    final now = _now;
    final record = MergeRecord(
      id: newUuid(),
      at: changeStamp(now, current.changedAt),
      kind: mergeKindOf(result),
      kept: mergeJsonOf(choices.kept.item),
      removed: [for (final item in gone) mergeJsonOf(item)],
      relinked: [for (final login in relink) mergeJsonOf(login)],
      relinkUndo: relinked.undo,
    );
    final store = DedupStore(_store);
    final undo = <Future<void> Function()>[];
    _bump();
    try {
      final answers = await store.loadAnswers(session);
      await store.saveAnswers(answers.pruned(_now).withMerge(record), session);
      undo.add(() => store.saveAnswers(answers, session));
      if (relink.isNotEmpty) {
        undo.add(
          await _applyEntries(
            session,
            edits: [for (final login in relink) _Edit(login, (held) => (held as Login).copyWith(accountId: choices.keptId))],
          ),
        );
      }
      // The items linked to the ones that go are linked to the item that stays, each as the vault holds it when its list is saved;
      // one the person may not change is left as it is
      final others = [
        for (final other in relinked.others)
          if (_mayWrite(other)) other,
      ];
      if (others.isNotEmpty) {
        undo.add(
          await _applyEntries(
            session,
            edits: [
              for (final other in others)
                _Edit(
                  other,
                  (held) =>
                      relinkOf().others.firstWhereOrNull((next) => next.runtimeType == held.runtimeType && next.id == held.id) ?? held,
                ),
            ],
          ),
        );
      }
      // The copies that go are moved to the Trash, not deleted
      undo.add(await _applyKind(session, put: [relinked.kept, for (final item in gone) _trashed(item)], at: now));
      ref
          .read(toastsProvider.notifier)
          .show(
            _t('vault.snack.duplicatesMerged', {'count': gone.length}),
            actionLabel: _t('app.undo'),
            onAction: () => unawaited(undoMerge(record.id, from: session)),
          );
      return true;
    } catch (_) {
      for (final step in undo.reversed) {
        try {
          await step();
        } catch (_) {
          // Best effort: the merge record is what Undo repairs a half merge from
        }
      }
      _toast('vault.snack.duplicatesMergeFailed', const {}, ToastSeverity.error);
      return false;
    }
  }

  /// Whether this phone has every file [result] takes from the items that go. Such a file no longer names the server file it
  /// had, which goes with its item, so it is sent again from here: one this phone never fetched would be lost.
  Future<bool> _hasTakenFiles(Object result, List<Object> gone) async {
    if (result is! SecureNote) return true;
    final unnamed = {
      for (final file in result.files)
        if (kmServerFileId(file) == null) file.id,
    };
    final store = ref.read(attachmentStoreProvider);
    final vaultId = state.vault.id;
    for (final note in gone.whereType<SecureNote>()) {
      for (final file in note.files) {
        if (unnamed.contains(file.id) && kmServerFileId(file) != null && !await store.exists(vaultId, file.id)) return false;
      }
    }
    return true;
  }

  /// Undoes the merge with [recordId], in the vault it was made in and no other (when [from] is given it must be the open session),
  /// and drops the record. The copies the merge took come back and the logins it relinked are linked as they were; the item that
  /// stayed goes back to what it was only while nothing changed it since, and a toast says when it stays as it is (core's
  /// `planUndo`). What is put back is stamped as just changed, so it outlives the removals sync may already have shared. False
  /// when there is no such record, it is older than 30 days, a copy is in a space the person may not change, or the save failed.
  Future<bool> undoMerge(String recordId, {VaultSession? from}) async {
    final session = state.session;
    if (session == null || (from != null && !identical(session, from))) return false;
    final store = DedupStore(_store);
    final undo = <Future<void> Function()>[];
    try {
      final answers = await store.loadAnswers(session);
      final record = answers.mergeRecords.firstWhereOrNull((record) => record.id == recordId);
      if (record == null || !record.undoable(_now)) return false;
      final taken = {for (final json in record.removed) json['id']};
      final held = {for (final entry in entriesOf(state.lists)) entry.id: entry};
      final plan = planUndo(
        record,
        find: (id) {
          final entry = held[id];
          // A copy still in the Trash is one the merge took away
          return entry != null && taken.contains(id) && _inTrash(entry) ? null : entry;
        },
      );
      if (plan == null) return false;
      // A copy changed since the merge moved it to the Trash comes out as it is now, not as the record has it
      final back = <VaultEntry<Object?>>[
        for (final item in plan.removed.whereType<VaultEntry<Object?>>())
          if (held[item.id] case final now? when now.changedAt > record.at) _outOfTrash(now) else item,
      ];
      if (back.any((item) => _refusesWrite(held[item.id] ?? item))) return false;
      final kept = plan.kept as VaultEntry<Object?>;
      final current = held[kept.id];
      final put = <Object>[if (!plan.keptEdited && current != null && _mayWrite(current)) kept, ...back];
      _bump();
      // A relinked login gets only its code back, and only while it still names the one that stayed
      final relinks = [
        for (final MapEntry(key: id, value: account) in plan.relinks.entries)
          if (held[id] case final Login login when _mayWrite(login)) _Edit(login, (item) => (item as Login).copyWith(accountId: account)),
      ];
      if (relinks.isNotEmpty) {
        undo.add(await _applyEntries(session, edits: relinks));
      }
      if (put.isNotEmpty) {
        undo.add(await _applyKind(session, put: put));
      }
      // The links the merge moved go back to the items they were taken from
      if (plan.relinkUndo.isNotEmpty) {
        final members = {record.kept['id'], ...taken};
        List<VaultEntry<Object?>> undone() => [
          for (final other in undoRelink(state.lists, plan.relinkUndo, now: _now))
            if (!members.contains(other.id) && _mayWrite(other)) other,
        ];
        final edits = [
          for (final other in undone())
            _Edit(other, (held) => undone().firstWhereOrNull((next) => next.runtimeType == held.runtimeType && next.id == held.id) ?? held),
        ];
        if (edits.isNotEmpty) {
          undo.add(await _applyEntries(session, edits: edits));
        }
      }
      await store.saveAnswers(answers.withoutMerge(recordId), session);
      _toast(plan.keptEdited ? 'vault.snack.duplicatesUndoneKept' : 'vault.snack.duplicatesUndone');
      return true;
    } catch (_) {
      for (final step in undo.reversed) {
        try {
          await step();
        } catch (_) {
          // Best effort, as when a merge fails
        }
      }
      _toast('vault.snack.duplicatesUndoFailed', const {}, ToastSeverity.error);
      return false;
    }
  }

  /// The last write of synced lists asked for. Each waits for the one before, so none is worked out from lists another is still
  /// writing, and none puts older lists over another's.
  Future<void> _applying = Future.value();

  /// Takes what sync merged; not a user change, so it doesn't start another sync. With [base], the lists the merge read, nothing is
  /// taken when the vault's lists are no longer those. False when nothing was taken, the vault having locked, its session been
  /// replaced or its lists changed: what goes with the merge (the ids it holds, a cache) must then not be kept, or the next run
  /// would read the entries this one brought as deleted here.
  Future<bool> applySynced(Lists lists, [Lists? base]) =>
      applyChange((current) => base == null || _sameEntries(current, base) ? lists : null);

  /// Takes [change] of the lists as they are when its turn comes, as [applySynced] takes a merge; a null from it takes nothing.
  Future<bool> applyChange(Lists? Function(Lists current) change) {
    final session = state.session;
    if (session == null) return Future.value(false);
    final done = _applying.then((_) => _applyChange(session, change));
    _applying = done.then<void>((_) {}, onError: (Object _) {});
    return done;
  }

  // The same entries need no comparing: building both sides of a large list stalls the screen
  static bool _differs(List<VaultEntry<Object?>> next, List<VaultEntry<Object?>> other) =>
      !identical(next, other) &&
      (next.length != other.length ||
          Iterable<int>.generate(next.length)
              .any((i) => !identical(next[i], other[i]) && canonical(next[i].toJson()) != canonical(other[i].toJson())));

  static bool _sameEntries(Lists a, Lists b) =>
      !_differs(a.accounts, b.accounts) &&
      !_differs(a.backupServices, b.backupServices) &&
      !_differs(a.keys, b.keys) &&
      !_differs(a.notes, b.notes) &&
      !_differs(a.passkeys, b.passkeys) &&
      !_differs(a.keyAccounts, b.keyAccounts) &&
      !_differs(a.contacts, b.contacts) &&
      !_differs(a.logins, b.logins) &&
      !_differs(a.cards, b.cards) &&
      !_differs(a.identities, b.identities) &&
      !_differs(a.files, b.files) &&
      !_differs(a.settings, b.settings);

  /// Keys, notes, passkeys, on-key accounts, contacts, logins, cards, identities and files are saved only when the change
  /// touched them. A change of the person's made while this saves goes over it, and is saved with it.
  Future<bool> _applyChange(VaultSession session, Lists? Function(Lists current) change) async {
    // A lock while the lists are written stops the writing with a [SessionWipedError]; the next sync merges them again
    if (!identical(state.session, session)) return false;
    final opened = state;
    var seen = state;
    final asked = change(state.lists);
    if (asked == null) return false;
    var merged = asked;
    Lists? written;
    // A second pass also writes what no longer is what the first one wrote
    bool writes(List<VaultEntry<Object?>> next, List<VaultEntry<Object?>> before, List<VaultEntry<Object?>>? last) =>
        _differs(next, before) || (last != null && _differs(next, last));
    while (true) {
      final revision = state.revision;
      if (writes(merged.accounts, opened.allAccounts, written?.accounts)) await _store.saveAccounts(merged.accounts, session);
      if (writes(merged.backupServices, opened.allBackupServices, written?.backupServices)) {
        await _store.saveBackupServices(merged.backupServices, session);
      }
      if (writes(merged.keys, opened.allKeys, written?.keys)) await _store.saveKeys(merged.keys, session);
      if (writes(merged.notes, opened.allNotes, written?.notes)) await _store.saveNotes(merged.notes, session);
      if (writes(merged.passkeys, opened.allPasskeys, written?.passkeys)) await _store.savePasskeys(merged.passkeys, session);
      if (writes(merged.keyAccounts, opened.allKeyAccounts, written?.keyAccounts)) {
        await _store.saveKeyAccounts(merged.keyAccounts, session);
      }
      if (writes(merged.contacts, opened.allContacts, written?.contacts)) await _store.saveContacts(merged.contacts, session);
      if (writes(merged.logins, opened.allLogins, written?.logins)) await _store.saveLogins(merged.logins, session);
      if (writes(merged.cards, opened.allCards, written?.cards)) await _store.saveCards(merged.cards, session);
      if (writes(merged.identities, opened.allIdentities, written?.identities)) await _store.saveIdentities(merged.identities, session);
      if (writes(merged.files, opened.allFiles, written?.files)) await _store.saveFiles(merged.files, session);
      if (writes(merged.settings, opened.reportSettings, written?.settings)) await _store.saveSettings(merged.settings, session);
      // Locked, or another vault, meanwhile: nothing of this goes into the state
      if (!identical(state.session, session)) return false;
      if (state.revision == revision) break;
      written = merged;
      merged = _withChanges(merged, from: seen, to: state);
      seen = state;
    }
    state = state.copyWith(
      accounts: merged.accounts,
      backupServices: merged.backupServices,
      keys: merged.keys,
      notes: merged.notes,
      passkeys: merged.passkeys,
      keyAccounts: merged.keyAccounts,
      contacts: merged.contacts,
      logins: merged.logins,
      cards: merged.cards,
      identities: merged.identities,
      files: merged.files,
      reportSettings: merged.settings,
    );
    return true;
  }

  /// [lists], which sync merged, with what the person changed between the states [from] and [to] over it: the entries they added
  /// or changed as they are now, and without the ones they removed.
  Lists _withChanges(Lists lists, {required VaultState from, required VaultState to}) {
    List<T> over<T extends VaultEntry<T>>(List<T> synced, List<T> was, List<T> now) {
      if (identical(was, now)) return synced;
      final before = {for (final entry in was) entry.id: entry};
      final after = {for (final entry in now) entry.id: entry};
      final ids = {for (final entry in synced) entry.id};
      return [
        for (final entry in synced)
          if (!before.containsKey(entry.id) || after.containsKey(entry.id))
            if (after[entry.id] case final mine? when !identical(mine, before[entry.id])) mine else entry,
        for (final entry in now)
          if (!ids.contains(entry.id) && !identical(entry, before[entry.id])) entry,
      ];
    }

    return Lists(
      accounts: over(lists.accounts, from.allAccounts, to.allAccounts),
      backupServices: over(lists.backupServices, from.allBackupServices, to.allBackupServices),
      keys: over(lists.keys, from.allKeys, to.allKeys),
      notes: over(lists.notes, from.allNotes, to.allNotes),
      passkeys: over(lists.passkeys, from.allPasskeys, to.allPasskeys),
      keyAccounts: over(lists.keyAccounts, from.allKeyAccounts, to.allKeyAccounts),
      contacts: over(lists.contacts, from.allContacts, to.allContacts),
      logins: over(lists.logins, from.allLogins, to.allLogins),
      cards: over(lists.cards, from.allCards, to.allCards),
      identities: over(lists.identities, from.allIdentities, to.allIdentities),
      files: over(lists.files, from.allFiles, to.allFiles),
      settings: over(lists.settings, from.reportSettings, to.reportSettings),
    );
  }
}

/// A change to an entry, made to the entry the vault holds when its list is saved: [entry] names the item (its kind and id), and
/// [change] gives the entry to save from the one held then.
class _Edit {
  const _Edit(this.entry, this.change);

  final VaultEntry<Object?> entry;
  final VaultEntry<Object?> Function(VaultEntry<Object?> held) change;
}

/// The items that named an item that was removed, now without it: their ids, and the step that puts them back as they were.
class _DroppedLinks {
  const _DroppedLinks(this.undo, this.ids);

  final Future<void> Function() undo;
  final List<String> ids;
}

/// The toasts a kind of vault item shows.
class _ItemMessages {
  const _ItemMessages({
    required this.added,
    required this.addFailed,
    required this.updateFailed,
    required this.removed,
    required this.removeFailed,
  });

  final String added;
  final String addFailed;
  final String updateFailed;

  /// Takes `{name}`.
  final String removed;
  final String removeFailed;
}

/// How the controller reads, writes and saves one kind of vault item.
class _ItemList<T extends VaultEntry<T>> {
  const _ItemList({required this.read, required this.write, required this.save, required this.name, required this.messages});

  final List<T> Function(VaultState state) read;
  final VaultState Function(VaultState state, List<T> items) write;
  final Future<void> Function(List<T> items, VaultSession session) save;

  /// What a toast calls the item.
  final String Function(T item) name;
  final _ItemMessages messages;
}
