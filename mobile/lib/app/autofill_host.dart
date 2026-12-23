import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart' as hash;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:kemlock_core/vault/item_links.dart' show codeOfLogin;

import '../core/ids.dart';
import '../core/public_suffixes.dart';
import '../core/toasts.dart';
import '../crypto/bytes.dart';
import '../crypto/p256.dart';
import '../features/autofill/autofill_copy.dart';
import '../features/autofill/form_inbox.dart';
import '../features/backup/two_factor_directory.dart';
import '../features/links/link_account.dart';
import '../features/logins/login_inbox.dart';
import '../features/logins/login_sites.dart';
import '../features/passkeys/passkey_inbox.dart';
import '../features/settings/prefs.dart';
import '../features/spaces/hidden_passwords.dart';
import '../features/spaces/space_policies.dart' show shortSpaceId;
import '../features/spaces/space_policies_provider.dart';
import '../features/sync/sync_store.dart';
import '../i18n/messages.dart';
import '../models/identity.dart';
import '../models/login.dart';
import '../models/passkey.dart';
import '../models/payment_card.dart';
import '../platform/autofill.dart';
import '../vault/new_ids.dart';
import '../vault/vault_controller.dart';
import 'breached_sites_host.dart';

/// Keeps the open vault's autofill copy in step with its accounts and
/// passkeys, as [SyncHost] keeps its sync running (openspec: add-passwords, the code-autofill spec):
/// written on unlock, so an update or a new key catches up, and again
/// whenever they change, whether by the person, an import or what sync
/// merged. It watches the lists rather than the revision, which sync
/// doesn't bump. Codes go in while autofill is on, passkeys while passkeys
/// are, with the vault's inbox key, and cards and identities while those
/// are on (Android). A vault with all of them off, or hidden from
/// the lock screen, has its copy removed instead.
class AutofillHost extends ConsumerStatefulWidget {
  const AutofillHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<AutofillHost> createState() => _AutofillHostState();
}

class _AutofillHostState extends ConsumerState<AutofillHost> {
  /// What was last handed to the phone, so an unchanged copy isn't written again.
  String? _last;

  /// What [_last] was made of, so a change of anything else in the vault doesn't build the copy again: it holds every login,
  /// and making it stalls the screen of a large vault.
  List<Object?>? _madeOf;

  /// Writes run one after another, so the last state wins.
  Future<void> _queue = Future.value();

  /// A write waits for its turn. It reads the state when it starts, so changes until then need no other.
  var _waiting = false;

  /// The last write handed the phone an inbox key, so passkeys or saving were on.
  var _inboxHanded = false;

  /// A drain is going, whose own write mustn't start another.
  var _draining = false;

  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    ref.listenManual(vaultControllerProvider, (_, _) => _update(), fireImmediately: true);
    ref.listenManual(prefsProvider, (_, _) => _update());
    // A space's chain that was read or changed decides which of its passkeys the phone may offer
    ref.listenManual(hiddenPasswordsProvider, (_, _) => _update());
    // What AutoFill saved while the vault was locked comes in once it is open, and whenever the app comes back
    ref.listenManual(vaultControllerProvider.select((state) => state.session), (_, session) {
      if (session != null) _drainLater();
    }, fireImmediately: true);
    _lifecycle = AppLifecycleListener(onResume: _drainLater);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  void _update() {
    if (_waiting) return;
    _waiting = true;
    _queue = _queue
        .then((_) {
          _waiting = false;
          return _write();
        })
        .catchError((Object _) {});
  }

  void _drainLater() => _queue = _queue.then((_) => _drain()).catchError((Object _) {});

  /// Takes what the phone saved for the open vault while it was locked:
  /// opens each inbox file with the vault's inbox key, adds the passkeys it
  /// doesn't hold, takes in the logins and generated passwords
  /// ([VaultController.takeLoginRecords]), writes the copy, and only then
  /// asks the phone to delete the files. A save that fails deletes nothing,
  /// so the files wait for the next try; doing it twice adds nothing twice.
  /// [evenIfOff] drains a vault whose passkeys or saving were just turned off.
  Future<void> _drain({bool evenIfOff = false}) async {
    if (!mounted || _draining) return;
    _draining = true;
    try {
      await _drainNow(evenIfOff: evenIfOff);
    } finally {
      _draining = false;
    }
  }

  Future<void> _drainNow({required bool evenIfOff}) async {
    final state = ref.read(vaultControllerProvider);
    final session = state.session;
    if (session == null || (!evenIfOff && (state.vault.hidden || !_takesInbox(ref.read(prefsProvider))))) return;
    final platform = ref.read(autofillPlatformProvider);
    final vaultId = state.vault.id;
    final files = await platform.readInbox(vaultId);
    if (!mounted) return;
    final controller = ref.read(vaultControllerProvider.notifier);
    // The key a replacement of the vault's key pair left behind, for passkeys made before it
    final previous = await controller.previousPasskeyInbox();
    if (files.isEmpty) {
      if (previous != null && mounted && ref.read(vaultControllerProvider).session == session) await controller.dropPreviousPasskeyInbox();
      return;
    }
    final inbox = await controller.passkeyInbox();
    if (inbox == null) return;
    final opened = <String>[];
    final passkeys = <Passkey>[];
    final logins = <LoginInboxRecord>[];
    final forms = <FormInboxRecord>[];
    var underPrevious = false;
    // A file says when it holds a login, a card or an identity, each of which opens with its own info; any other is a passkey
    Future<void> open(String content, P256KeyPair key) async {
      if (isLoginFile(content)) {
        logins.add(await openLoginRecord(content, key));
      } else if (isFormFile(content)) {
        forms.add(await openFormRecord(content, key));
      } else {
        passkeys.add((await openInboxRecord(content, key)).toPasskey(newUuid()));
      }
    }

    for (final file in files) {
      try {
        await open(file.content, inbox);
        opened.add(file.name);
      } on InboxFileError {
        if (previous == null) continue; // Not this vault's, or damaged: left where it is
        try {
          await open(file.content, previous);
          opened.add(file.name);
          underPrevious = true;
        } on InboxFileError {
          // Not this vault's under either key, or damaged: left where it is
        }
      }
    }
    if (!mounted || ref.read(vaultControllerProvider).session != session) return;
    // No file waits under the previous key any more: it has done its part
    if (previous != null && !underPrevious) await controller.dropPreviousPasskeyInbox();
    if (opened.isEmpty || !mounted) return;
    final added = passkeys.isEmpty ? 0 : await controller.addPasskeys(passkeys);
    if (added == null || !mounted) return;
    final suffixes = logins.isEmpty ? null : await ref.read(publicSuffixListProvider.future);
    final taken = logins.isEmpty ? (added: 0, updated: 0) : await controller.takeLoginRecords(logins, suffixes: suffixes);
    // A save that failed: the files wait for the next try, which adds nothing twice
    if (taken == null || !mounted) return;
    final kept = forms.isEmpty ? (cards: 0, identities: 0) : await _takeForms(forms, session);
    if (kept == null || !mounted) return;
    await _write();
    await platform.clearInbox(vaultId, opened);
    if (!mounted) return;
    final toasts = ref.read(toastsProvider.notifier);
    if (kept.cards > 0) {
      toasts.show(context.t('forms.inbox.cards', {'count': kept.cards}));
    } else if (kept.identities > 0) {
      toasts.show(context.t('forms.inbox.identities', {'count': kept.identities}));
    } else if (taken.added > 0) {
      toasts.show(context.t('logins.inbox.added', {'count': taken.added}));
    } else if (taken.updated > 0) {
      toasts.show(context.t('logins.inbox.updated', {'count': taken.updated}));
    } else if (added > 0) {
      toasts.show(context.t('passkeys.inbox.added', {'count': added}));
    }
  }

  /// Adds the cards and identities AutoFill saved, one at a time, skipping one the vault already holds: by id, or a card by
  /// its number, an identity by its name and email, so taking the same files again adds nothing twice. The counts added, or
  /// null when a save failed, which leaves the files for the next try.
  Future<({int cards, int identities})?> _takeForms(List<FormInboxRecord> records, Object session) async {
    final controller = ref.read(vaultControllerProvider.notifier);
    var cards = 0;
    var identities = 0;
    String folded(String? text) => (text ?? '').trim().toLowerCase();
    for (final record in [...records]..sort((a, b) => a.at.compareTo(b.at))) {
      if (!mounted || ref.read(vaultControllerProvider).session != session) return null;
      final held = ref.read(vaultControllerProvider);
      switch (record) {
        case CardInboxRecord():
          final digits = cardDigits(record.number);
          final cardId = ref.read(newIdsProvider.notifier).current(record.id);
          if (held.cards.any((card) => card.id == cardId || (digits.isNotEmpty && cardDigits(card.number ?? '') == digits))) continue;
          if (!await controller.addCard(record.toCard())) return null;
          cards++;
        case IdentityInboxRecord():
          bool same(Identity identity) {
            if (identity.id == ref.read(newIdsProvider.notifier).current(record.id)) return true;
            final email = folded(record.email);
            if (email.isEmpty || folded(identity.email) != email) return false;
            return folded(identity.name) == folded(record.name) || folded(identity.fullName) == folded(record.name);
          }

          if (held.identities.any(same)) continue;
          if (!await controller.addIdentity(record.toIdentity())) return null;
          identities++;
      }
    }
    return (cards: cards, identities: identities);
  }

  Future<void> _write() async {
    if (!mounted) return;
    final state = ref.read(vaultControllerProvider);
    if (!state.isUnlocked) return;
    final vault = state.vault;
    // Turned off, or the vault hidden: what the phone made meanwhile comes in before it forgets the inbox key
    if ((!_takesInbox(ref.read(prefsProvider)) || vault.hidden) && _inboxHanded && !_draining) {
      await _drain(evenIfOff: true);
      if (!mounted) return;
    }
    final prefs = ref.read(prefsProvider);
    final platform = ref.read(autofillPlatformProvider);
    if (!_fills(prefs) || vault.hidden) {
      final removed = 'removed:${vault.id}';
      if (_last == removed) return;
      _last = removed;
      _madeOf = null;
      try {
        await platform.removeVault(vault.id);
        _inboxHanded = false;
      } catch (_) {
        // Something of the copy stayed: removed again on the next change or unlock
        _last = null;
      }
      return;
    }
    TwoFactorDirectory? directory;
    try {
      directory = await ref.read(twoFactorDirectoryProvider.future);
    } catch (_) {
      // Without the directory, accounts match only by an issuer that is a domain.
    }
    // Without the list (null), a directory domain's parent is found by AutoFill's own rule
    final suffixes = await ref.read(publicSuffixListProvider.future);
    if (!mounted) return;
    // The vault may have changed while the directory loaded; the next update writes that.
    final now = ref.read(vaultControllerProvider);
    if (!now.isUnlocked || now.vault.id != vault.id) return;
    final current = ref.read(prefsProvider);
    final access = ref.read(hiddenPasswordsProvider);
    final SyncSnapshot(:settings, spaceNames: kept) = ref.read(syncProvider);
    final policies = ref.read(spacePoliciesProvider);
    final owner = ref.read(linkAccountProvider);
    // The inbox key, made when passkeys or saving logins were turned on, lets the phone save new ones
    final inbox = _takesInbox(current) ? await ref.read(vaultControllerProvider.notifier).passkeyInbox() : null;
    if (!mounted) return;
    final inboxKey = inbox == null ? null : b64(inbox.point);
    // Lists that didn't change are the same objects
    final madeOf = <Object?>[
      vault.id,
      now.allAccounts,
      now.allLogins,
      now.allPasskeys,
      now.allCards,
      now.allIdentities,
      current,
      access,
      settings,
      kept,
      policies,
      owner,
      directory,
      suffixes,
      inboxKey,
    ];
    if (_last != null && _same(_madeOf, madeOf)) return;
    // A login's domains count for the account linked to it, so its code is offered on the page after the password
    final linkedDomains = <String, List<String>>{};
    // The code that goes with each login, however the two are linked
    final codes = {for (final login in now.logins) login.id: codeOfLogin(login, now.accounts, account: owner)};
    for (final login in now.logins) {
      if (codes[login.id]?.id case final accountId?) {
        linkedDomains[accountId] = [...?linkedDomains[accountId], ...loginDomains(login, suffixes: suffixes)];
      }
    }
    final entries = current.autofill
        ? autofillEntries(now.accounts, directory: directory, suffixes: suffixes, linkedDomains: linkedDomains)
        : const <AutofillEntry>[];
    // The passkeys the member may sign in with: their own, and a space's only where its verified chain lets them use it (read-only
    // and hidden-password members included, but not while the space closed its passkeys), so the phone never holds one it shouldn't
    // offer. A space whose chain isn't known yet is left out until it is, failing closed.
    final passkeys = current.passkeys
        ? [
            for (final passkey in now.passkeys)
              if (access.canUsePasskey(passkey)) passkey,
          ]
        : const <Passkey>[];
    final spaceNames = {
      for (final passkey in passkeys)
        if (passkey.spaceId case final id? when id.isNotEmpty)
          id: spaceName(settings, id) ?? policies.nameOf(id) ?? kept.spaces[id] ?? shortSpaceId(id),
    };
    // The account a login is linked to, whose code the phone copies after filling it, while that is on
    AutofillEntry? linkedCode(Login login) {
      final account = current.copyLinkedCode ? codes[login.id] : null;
      return account == null ? null : autofillEntry(account);
    }

    final logins = current.passwords
        ? [
            for (final login in now.logins)
              AutofillLogin(
                id: login.id,
                name: login.name,
                username: login.username,
                password: login.password,
                domains: loginDomains(login, suffixes: suffixes),
                totp: linkedCode(login),
              ),
          ]
        : const <AutofillLogin>[];
    final cards = current.autofillCards ? [for (final card in now.cards) AutofillCard.of(card)] : const <AutofillCard>[];
    final identities = current.autofillIdentities
        ? [for (final identity in now.identities) AutofillIdentity.of(identity)]
        : const <AutofillIdentity>[];
    final copy = jsonEncode(
      autofillCopy(vault.id, entries, passkeys: passkeys, logins: logins, cards: cards, identities: identities, spaceNames: spaceNames),
    );
    final names = current.autofill && current.autofillNames;
    final index = names || current.passkeys || current.passwords || cards.isNotEmpty || identities.isNotEmpty
        ? jsonEncode(
            autofillIndex(
              vault.id,
              names ? entries : const [],
              passkeys: passkeys,
              logins: logins,
              cards: cards,
              identities: identities,
              spaceNames: spaceNames,
            ),
          )
        : null;
    final takes = VaultTakes(
      passkeys: current.passkeys && inboxKey != null,
      logins: current.passwords && current.passwordSaving && inboxKey != null,
      suggest: current.passwords && current.passwordSuggesting,
      forms: _savesForms(current) && inboxKey != null,
      copyCode: current.copyLinkedCode,
      clearSeconds: current.clipboardDelay?.inSeconds ?? 0,
    );
    // Keep only a SHA-256 digest of the last payload so plaintext secrets are not duplicated in memory.
    final digest = hash.sha256.convert(utf8.encode('${vault.id}\n$copy\n$index\n$inboxKey\n$takes')).toString();
    _madeOf = madeOf;
    if (_last == digest) return;
    _last = digest;
    try {
      await platform.writeVault(vault.id, copy, index, inboxKey: inboxKey, takes: takes);
      _inboxHanded = inboxKey != null;
    } catch (_) {
      // Written again on the next change or unlock; Settings shows why it can't.
      _last = null;
    }
  }

  static bool _same(List<Object?>? a, List<Object?> b) {
    if (a == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      // The key is a new text each time it is read
      if (!identical(a[i], b[i]) && !(a[i] is String && a[i] == b[i])) return false;
    }
    return true;
  }

  /// Whether the phone needs the vault's inbox key: to save passkeys, logins, or cards and identities.
  static bool _takesInbox(Prefs prefs) => prefs.passkeys || (prefs.passwords && prefs.passwordSaving) || _savesForms(prefs);

  /// Whether the phone saves the cards and identities forms send.
  static bool _savesForms(Prefs prefs) => (prefs.autofillCards || prefs.autofillIdentities) && prefs.formSaving;

  /// Whether anything of this vault is filled or saved by the phone.
  static bool _fills(Prefs prefs) => prefs.autofill || prefs.passkeys || prefs.passwords || prefs.autofillCards || prefs.autofillIdentities;

  @override
  Widget build(BuildContext context) => BreachedSitesHost(child: widget.child);
}
