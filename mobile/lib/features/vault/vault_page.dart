import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:kemlock_core/vault/item_links.dart' show codeOfLogin;
import 'package:material_ui/material_ui.dart';

import '../../app/encrypted_bar.dart';
import '../../app/shell_page.dart';
import '../../core/now.dart';
import '../../core/providers.dart';
import '../../core/toasts.dart';
import '../../i18n/messages.dart';
import '../../models/login.dart';
import '../../models/vault_key.dart';
import '../../platform/secret_clipboard.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import '../../vault/vault_providers.dart';
import '../accounts/service_tile.dart';
import '../backup/backup_nudge.dart';
import '../cards/card_sheet.dart';
import '../contacts/contact_keys.dart';
import '../contacts/contact_person.dart' show personLine;
import '../contacts/contact_sheet.dart';
import '../contacts/contact_standing.dart';
import '../contacts/contact_widgets.dart';
import '../files/file_sheet.dart';
import '../files/file_size.dart';
import '../identities/identity_sheet.dart';
import '../keys/key_bridge.dart';
import '../keys/key_health.dart';
import '../keys/key_reminders.dart';
import '../keys/key_sheet.dart';
import '../keys/key_standing.dart';
import '../keys/key_widgets.dart';
import '../keys/ssh_fingerprint.dart';
import '../keys/verify_sheet.dart';
import '../links/link_account.dart';
import '../logins/login_health.dart';
import '../logins/login_listing.dart';
import '../logins/login_sheet.dart';
import '../passkeys/passkey_sheet.dart';
import '../pgp/pgp_actions.dart';
import '../security/change_password_requests.dart' show changePasswordRequestsProvider, mayEditRequestedLogin;
import '../security/security_page.dart' show SecurityEntryRow;
import '../settings/prefs.dart';
import '../spaces/hidden_passwords.dart';
import '../spaces/space_choices.dart';
import '../spaces/space_policies_provider.dart';
import '../sync/account/account_emergency_access.dart' show EmergencyRequestsNotice;
import '../sync/sync_stopped.dart';
import '../sync/sync_store.dart';
import '../trash/trash_page.dart' show TrashEntryRow;
import 'last_used.dart';
import 'owner_check.dart';
import 'shown_filter.dart';
import 'vault_filters.dart';
import 'vault_items.dart';
import 'vault_organise.dart';
import 'vault_start.dart';

/// How long a copied login's row stays lit.
const _copiedFor = Duration(milliseconds: 1600);

/// The rows that rise into place as the tab is arrived at; further down none would be seen doing it.
const _risingRows = 12;

/// How long typing has to pause before the list is searched.
const _searchDelay = Duration(milliseconds: 100);

/// The rows of the vault and what else is worked out of everything it holds, with what they were worked out [from].
class _Listed {
  const _Listed({
    required this.from,
    required this.rows,
    required this.meta,
    required this.tags,
    required this.spaces,
    required this.copyable,
    required this.standings,
  });

  final List<Object?> from;
  final VaultRows rows;
  final Map<String, VaultItemMeta> meta;
  final List<String> tags;
  final List<String> spaces;

  /// The logins whose row can copy a password: one there is, that no space hides.
  final Set<String> copyable;

  /// Each PGP key's standing.
  final List<KeyStanding> standings;
}

/// The Vault tab, the app's first: the vault's logins, keys, notes and more,
/// filtered by kind starting on Logins, pinned ones first, and searched by
/// what they hold, whatever the filter. A login's row copies its password
/// too, unless it has none or a space hides it. A PGP key that is expiring
/// soon, expired or revoked carries a tag saying so, and under the Keys
/// filter the PGP keys sit in a group of their own. Each opens where it is
/// edited. The first time the vault holds a PGP key that will expire, a card
/// offers to warn before it does, once. The Keys filter ends with "Verify an
/// SSH signature", whatever keys the vault holds. Other people's public keys
/// are listed under All and Keys in a section of their own, after the vault's
/// own items, each with its initials and whether its fingerprint was checked.
/// A vault with no login starts with [VaultStart].
class VaultPage extends ConsumerStatefulWidget {
  const VaultPage({super.key});

  @override
  ConsumerState<VaultPage> createState() => _VaultPageState();
}

class _VaultPageState extends ConsumerState<VaultPage> {
  final _query = TextEditingController();

  /// The tags the list is narrowed to (an item with any of them), and the space ([vaultOwnSpace] for the vault's own); not kept.
  final _tags = <String>{};
  String? _space;

  /// True until the page has been drawn once or its list changed by hand: only rows made until then rise into place.
  var _arriving = true;

  /// What the search looks for: the field's text once typing pauses, and at once when it is emptied.
  var _searched = '';
  Timer? _searching;

  /// The rows, kept from one build to the next, so that a keystroke or a tap reads them instead of making them. They hold the
  /// names of secrets, so they go with the page, and at once when the vault is no longer open. No password is ever part of one.
  _Listed? _listed;

  /// Whether a copy is waiting to be told who it is, so that a second tap doesn't ask again over the first.
  var _copying = false;

  /// In the wide layout, the login whose sheet the detail pane holds, and how many were opened there, so that one closing
  /// because another took its place doesn't unmark that one.
  String? _opened;

  /// The pane [_opened]'s sheet is in. A pane that went away took the sheet with it, without a word, and the next one is empty.
  Object? _openedIn;
  var _openings = 0;

  /// Opens [login]'s sheet, marking its row for as long as the sheet is in the pane beside the list.
  Future<void> _openLogin(Login login) async {
    final pane = DetailPaneScope.maybeOf(context);
    if (pane == null) return showLoginSheet(context, login);
    final opening = ++_openings;
    setState(() {
      _opened = login.id;
      _openedIn = pane.open;
    });
    await showLoginSheet(context, login);
    if (mounted && opening == _openings) setState(() => _opened = null);
  }

  @override
  void initState() {
    super.initState();
    _query.addListener(_onQuery);
    WidgetsBinding.instance.addPostFrameCallback((_) => _arriving = false);
  }

  void _onQuery() {
    _searching?.cancel();
    final text = _query.text;
    if (text.trim().isEmpty) {
      _search(text);
    } else if (text != _searched) {
      _searching = Timer(_searchDelay, () => _search(text));
    }
  }

  void _search(String text) {
    if (!mounted || text == _searched) return;
    setState(() {
      _arriving = false;
      _searched = text;
    });
  }

  /// Copies the password of the login [id], once Settings' question of who it is has been answered, when it asks one. True
  /// when it was copied. The login is read after the answer: by then it may be changed or gone, its password hidden by a
  /// space, or the vault locked.
  Future<bool> _copyPassword(String id) async {
    if (_copying) return false;
    _copying = true;
    try {
      final copied = context.t('logins.copied.password');
      final session = ref.read(vaultControllerProvider).session;
      if (ref.read(prefsProvider).askBeforeSecret) {
        final reason = context.t('logins.reveal.confirm');
        if (!await ref.read(ownerCheckProvider)(context, ref, reason) || !mounted) return false;
      }
      final state = ref.read(vaultControllerProvider);
      final login = state.logins.firstWhereOrNull((l) => l.id == id);
      final password = login?.password;
      if (!state.isUnlocked || state.session != session || login == null || password == null || password.isEmpty) return false;
      if (ref.read(hiddenPasswordsProvider).hides(login)) return false;
      if (!await ref.read(secretClipboardProvider).copy(password) || !mounted) return false;
      ref.read(lastUsedProvider.notifier).record(id);
      ref.read(toastsProvider.notifier).show(copied);
      return true;
    } finally {
      _copying = false;
    }
  }

  @override
  void dispose() {
    _searching?.cancel();
    _listed = null;
    _query.dispose();
    super.dispose();
  }

  void _open(VaultListItem item) {
    ref.read(lastUsedProvider.notifier).record(item.id);
    switch (item.kind) {
      case VaultItemKind.login:
        final login = ref.read(vaultControllerProvider).logins.where((l) => l.id == item.id).firstOrNull;
        if (login != null) unawaited(_openLogin(login));
      case VaultItemKind.card:
        final card = ref.read(vaultControllerProvider).cards.where((c) => c.id == item.id).firstOrNull;
        if (card != null) unawaited(showCardSheet(context, card));
      case VaultItemKind.identity:
        final identity = ref.read(vaultControllerProvider).identities.where((i) => i.id == item.id).firstOrNull;
        if (identity != null) unawaited(showIdentitySheet(context, identity));
      case VaultItemKind.note:
        context.go('/vault/notes/${item.id}');
      case VaultItemKind.file:
        final file = ref.read(vaultControllerProvider).files.where((f) => f.id == item.id).firstOrNull;
        if (file != null) unawaited(showFileSheet(context, file));
      case VaultItemKind.passkey:
        final passkey = ref.read(vaultControllerProvider).passkeys.where((p) => p.id == item.id).firstOrNull;
        if (passkey != null) unawaited(showPasskeySheet(context, passkey));
      case VaultItemKind.key:
        final key = ref.read(vaultControllerProvider).keys.where((k) => k.id == item.id).firstOrNull;
        if (key != null) unawaited(showKeySheet(context, key));
      case VaultItemKind.contact:
        final contact = ref.read(vaultControllerProvider).contacts.where((c) => c.id == item.id).firstOrNull;
        if (contact != null) unawaited(showContactSheet(context, contact));
    }
  }

  /// Answers the offer of key reminders, which is then never made again.
  /// Accepting asks the phone for permission to notify.
  Future<void> _answerOffer(bool accept) async {
    if (!accept) return ref.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(keyRemindersOffered: true));
    final denied = context.t('settings.keyReminders.denied');
    final toasts = ref.read(toastsProvider.notifier);
    if (!await turnKeyRemindersOn(ref)) toasts.show(denied, severity: ToastSeverity.error);
  }

  /// Works the rows out of the open vault. [from] is what they are worked out of, which the build watched.
  _Listed _list(VaultState state, DateTime now, String locale, List<Object?> from) {
    final messages = context.messages;
    final keyListings = <String, KeyListing>{};
    for (final key in state.keys) {
      // An SSH key's fingerprint, hashed once per unlock
      if (key.kind == KeyKind.ssh) {
        keyListings[key.id] = KeyListing(sshFingerprint: ref.read(sshFingerprintProvider(key.id)));
      }
      if (key.kind != KeyKind.pgp) continue;
      final info = ref.read(pgpKeyInfoProvider(key.id));
      final standing = keyStanding(info, now);
      keyListings[key.id] = KeyListing(
        standing: standing,
        tag: standingLabel(messages, standing),
        pgpLine: info == null ? null : pgpListLine(info),
        cardTag: key.isOnCard ? messages.t('keys.card.tag') : null,
        cardWords: key.isOnCard ? messages.t('keys.card.search') : null,
        version6: info?.version == 6,
        postQuantum: info != null && pgpReadersMessageId(info) != null,
      );
    }
    // Each contact's check and the standing of its key, against the clock now
    final contactListings = <String, ContactListing>{};
    for (final contact in state.contacts) {
      // A person with no key has none to check: they are listed by their details
      if (!contact.hasKey) {
        contactListings[contact.id] = ContactListing(checked: true, line: personLine(contact) ?? context.t('contacts.person.noKeyShort'));
        continue;
      }
      final info = ref.read(contactKeyInfoProvider(contact.id));
      final standing = contactStanding(contact, now, info: info);
      contactListings[contact.id] = ContactListing(
        checked: standing.checked,
        line: contactCheckLine(context, standing, now),
        standing: info == null ? null : standing.key,
        tag: info == null ? null : standingLabel(messages, standing.key),
        userIds: info?.userIds ?? const [],
        fingerprint: standing.fingerprint,
      );
    }
    // Each login's tag: a health warning, else New for a few days after AutoFill saved it, else Code when one is linked
    final accounts = state.accounts;
    final owner = ref.read(linkAccountProvider);
    final health = ref.read(loginHealthProvider);
    // A login a space's manager asked to change is tagged for the members who can change it
    final hidden = ref.read(hiddenPasswordsProvider);
    final policies = ref.read(spacePoliciesProvider);
    final requested = ref.read(changePasswordRequestsProvider).requestedIds([
      for (final login in state.logins)
        if (login.spaceId != null && mayEditRequestedLogin(policies, hidden, login)) login,
    ]);
    final loginListings = {
      for (final login in state.logins)
        login.id: loginListing(
          messages,
          login,
          now: now,
          hasCode: codeOfLogin(login, accounts, account: owner) != null,
          locale: locale,
          warnings: health.of(login.id),
          changeRequested: requested.contains(login.id),
        ),
    };
    // A card past its expiry month carries a tag saying so
    final cardTags = {
      for (final card in state.cards)
        if (card.isExpired(now)) card.id: messages.t('vault.card.expired'),
    };
    // A File item's line: its size and the day it was added
    final fileLines = {for (final file in state.files) file.id: fileLine(context, file, locale)};
    // The tags and spaces the list can be narrowed to
    final meta = vaultItemMeta(state);
    return _Listed(
      from: from,
      rows: vaultRows(
        state,
        keyListings: keyListings,
        contactListings: contactListings,
        loginListings: loginListings,
        cardTags: cardTags,
        fileLines: fileLines,
      ),
      meta: meta,
      tags: vaultTags(meta),
      spaces: vaultSpaces(meta),
      copyable: {
        for (final login in state.logins)
          if ((login.password?.isNotEmpty ?? false) && !hidden.hides(login)) login.id,
      },
      standings: [for (final listing in keyListings.values) ?listing.standing],
    );
  }

  @override
  Widget build(BuildContext context) {
    // Only what the page shows of the vault: a change to anything else doesn't build it
    final (open, vault, logins, cards, identities, keys, notes, files, passkeys, contacts, accounts) = ref.watch(
      vaultControllerProvider.select(
        (s) => (s.isUnlocked, s.vault, s.logins, s.cards, s.identities, s.keys, s.notes, s.files, s.passkeys, s.contacts, s.accounts),
      ),
    );
    if (!open) _listed = null;
    final now = ref.watch(clockProvider)();
    final locale = Localizations.localeOf(context).toLanguageTag();
    final policies = ref.watch(spacePoliciesProvider);
    // Everything a row says comes of these: while they are the same, so are the rows
    final from = <Object?>[
      ...[logins, cards, identities, keys, notes, files, passkeys, contacts, accounts],
      context.messages,
      locale,
      // Ages and expiry dates are told against the clock
      now.millisecondsSinceEpoch ~/ Duration.millisecondsPerMinute,
      ref.watch(loginHealthProvider),
      ref.watch(changePasswordRequestsProvider),
      ref.watch(hiddenPasswordsProvider),
      policies,
      // Read from each key, and kept by their providers
      for (final key in keys)
        if (key.kind == KeyKind.ssh)
          ref.watch(sshFingerprintProvider(key.id))
        else if (key.kind == KeyKind.pgp)
          ref.watch(pgpKeyInfoProvider(key.id)),
      for (final contact in contacts)
        if (contact.hasKey) ref.watch(contactKeyInfoProvider(contact.id)),
    ];
    final held = _listed;
    final listed = held != null && const ListEquality<Object?>().equals(held.from, from)
        ? held
        : _list(ref.read(vaultControllerProvider), now, locale, from);
    _listed = open ? listed : null;
    final (sort, _, _) = ref.watch(prefsProvider.select((p) => (p.vaultSort, p.keyReminders, p.keyRemindersOffered)));
    final offerReminders = offersKeyReminders(
      vault: vault,
      listed: ref.watch(vaultRegistryProvider).isListed(vault.id),
      prefs: ref.read(prefsProvider),
      standings: listed.standings,
    );
    final allTags = listed.tags;
    final spaces = listed.spaces;
    final copyable = listed.copyable;
    // A tag or space that no item has any more narrows nothing
    final activeTags = {
      for (final tag in _tags)
        if (allTags.contains(tag)) tag,
    };
    final activeSpace = _space == null || _space == vaultOwnSpace || spaces.contains(_space) ? _space : null;
    final syncSettings = ref.watch(syncProvider.select((sync) => sync.settings));
    // The server's spaces are named by the server, read only while there is a space to filter by
    final serverNames = spaces.isEmpty ? null : ref.watch(serverSpaceNamesProvider).value?.spaces;
    final filter = ref.watch(shownVaultFilterProvider);
    final searching = _searched.trim().isNotEmpty;
    final items = shownVaultItems(
      listed.rows,
      // A search covers every kind, whichever one is on show
      filter: searching ? VaultFilter.all : filter,
      query: _searched,
      tags: activeTags,
      space: activeSpace,
      sort: sort,
      meta: listed.meta,
      lastUsed: sort == VaultSort.lastUsed ? ref.watch(lastUsedProvider) : const {},
    );
    final shown = items.pgp.length + items.ssh.length + items.pinned.length + items.rest.length + items.contacts.length;
    // With the PGP or the SSH keys in their group, what follows them is the other keys
    final restLabel = items.pgp.isNotEmpty || items.ssh.isNotEmpty
        ? 'vault.section.otherKeys'
        : searching
        ? 'accounts.section.results'
        : filter == VaultFilter.logins
        ? 'vault.section.logins'
        : filter == VaultFilter.all
        ? 'vault.section.all'
        : filter.labelId;
    // Under Logins, a vault that holds other things but no login yet offers the steps to one, in place of the list
    final startSteps = filter == VaultFilter.logins && !searching && logins.isEmpty;
    // On a phone, once the window is narrow again, or in a pane made anew, no sheet is beside the list
    final pane = DetailPaneScope.maybeOf(context);
    final selected = pane != null && pane.open == _openedIn ? _opened : null;
    // A section: its label and its card, whose rows are built as they come into view
    List<Widget> section(String key, String labelId, List<VaultListItem> list, {bool pgpGroup = false, bool appears = false}) => [
      if (list.isNotEmpty) ...[
        SliverToBoxAdapter(key: ValueKey('label:$key'), child: SectionLabel(context.t(labelId))),
        _ItemSliver(
          key: ValueKey(key),
          items: list,
          onOpen: _open,
          copyable: copyable,
          onCopy: _copyPassword,
          arriving: () => _arriving && filter == VaultFilter.logins,
          appears: appears,
          pgpGroup: pgpGroup,
          selected: selected,
        ),
      ],
    ];

    return ShellPage.slivers(
      slivers: [
        SliverList.list(
          key: const ValueKey('vault-head'),
          children: [
            const EncryptedBar(),
            PageTitle(title: context.t('vault.title'), count: items.total == 0 ? null : items.total),
            const SyncStoppedNotice(),
            const LeftSpacesNotice(),
            const EmergencyRequestsNotice(),
            if (items.total == 0) ...[
              const VaultStart(key: ValueKey('vault-start'), whole: true),
              // Codes alone leave the vault at its start, and are still to back up
              const BackupNudge(),
            ] else ...[
              // While searching, what was found has the room above the keyboard. Its place in the list stays: without it the
              // search field under it is made anew at the first letter, and loses the keyboard
              if (offerReminders)
                searching ? const SizedBox.shrink() : _RemindersOffer(onAnswer: (accept) => unawaited(_answerOffer(accept))),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: SearchField(
                      controller: _query,
                      label: context.t('vault.searchLabel'),
                      hint: context.t('vault.search', {'count': items.total}),
                      clearLabel: context.t('accounts.clearSearch'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  VaultSortButton(
                    sort: sort,
                    onSelect: (sort) => ref.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(vaultSort: sort)),
                  ),
                ],
              ),
              // A search covers every kind, so while one is on there is no kind to pick, and no action of one kind
              if (!searching) ...[
                const SizedBox(height: 12),
                SegmentedControl<VaultFilter>(
                  options: [
                    for (final kind in VaultFilter.values)
                      SegmentOption(value: kind, label: context.t(kind.labelId), icon: Icon(kind.icon)),
                  ],
                  value: filter,
                  onChanged: (kind) {
                    _arriving = false;
                    ref.read(shownVaultFilterProvider.notifier).show(kind);
                  },
                  semanticLabel: context.t('vault.filter.label'),
                  size: SegmentSize.small,
                  // The kinds' names don't share a phone's width: there each is its icon, as in the extension
                  scrollable: true,
                  iconsWhenTight: true,
                ),
              ],
              if (allTags.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: VaultTagFilter(
                    tags: allTags,
                    active: activeTags,
                    onToggle: (tag) => setState(() {
                      _arriving = false;
                      _tags.contains(tag) ? _tags.remove(tag) : _tags.add(tag);
                    }),
                    onClear: () => setState(() {
                      _arriving = false;
                      _tags.clear();
                    }),
                  ),
                ),
              if (spaces.isNotEmpty)
                VaultSpaceFilter(
                  spaces: spaces,
                  nameOf: (id) =>
                      spaceName(syncSettings, id) ?? policies.nameOf(id) ?? serverNames?[id] ?? context.t('vault.space.unnamed'),
                  active: activeSpace,
                  ownSpace: vaultOwnSpace,
                  onSelect: (space) => setState(() {
                    _arriving = false;
                    _space = space;
                  }),
                ),
              if (filter == VaultFilter.keys && !searching) const PgpActionsRow(),
              if (filter == VaultFilter.keys && !searching) const KeyHealthRow(),
              if (filter == VaultFilter.logins && !searching)
                const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: Group(key: ValueKey('security-entry'), children: [SecurityEntryRow()]),
                ),
              // This is the tab the app opens on, so what no backup holds is said here as on the Codes tab
              if (!searching) const BackupNudge(),
              if (startSteps)
                const VaultStart(key: ValueKey('vault-start'))
              else if (shown == 0)
                EmptyState(
                  icon: Icon(searching ? Icons.search_off_rounded : _filterIcon(filter)),
                  title: searching ? context.t('vault.noMatches.title', {'query': _searched.trim()}) : context.t('vault.noneOfKind'),
                  body: searching ? context.t('vault.noMatches.body') : null,
                ),
            ],
          ],
        ),
        if (!startSteps) ...[
          ...section('pgp-keys', 'vault.section.pgp', items.pgp, pgpGroup: true),
          ...section('ssh-keys', 'vault.section.ssh', items.ssh, appears: true),
          ...section('pinned-items', 'accounts.section.pinned', items.pinned),
          ...section('rest-items', restLabel, items.rest),
          ...section('contacts', 'vault.section.contacts', items.contacts, appears: true),
        ],
        SliverList.list(
          key: const ValueKey('vault-foot'),
          children: [
            // Checking someone else's SSH signature needs no key of the vault
            if (items.total > 0 && filter == VaultFilter.keys && !searching) ...[
              const SizedBox(height: 26),
              Group(
                key: const ValueKey('verify-ssh'),
                children: [
                  GroupRow(
                    first: true,
                    icon: const Icon(Icons.verified_outlined),
                    primary: context.t('keys.verify.entry'),
                    onTap: () => unawaited(showVerifySheet(context)),
                  ),
                ],
              ),
            ],
            // Sends are made from the open vault and listed on a page of their own
            const SizedBox(height: 26),
            Group(
              key: const ValueKey('sends-entry'),
              children: [
                GroupRow(
                  first: true,
                  icon: const Icon(Icons.send_rounded),
                  primary: context.t('sends.title'),
                  secondary: context.t('sends.subtitle'),
                  onTap: () => context.go('/vault/sends'),
                ),
              ],
            ),
            // What was deleted stays 30 days on a page of its own, where it can be restored
            const SizedBox(height: 26),
            const Group(key: ValueKey('trash-entry'), children: [TrashEntryRow()]),
          ],
        ),
      ],
    );
  }
}

/// A row's tag popping in after its row. Below the rows that rise it is there at once: no one would see it arrive, and it would
/// stay unseen and keep its animation ticking for as long as its place in a long list says.
class _Tag extends StatefulWidget {
  const _Tag({required this.index, required this.pops, required this.child});

  final int index;

  /// Whether the tag pops in when it is made; read once, so a row scrolled away and back shows its tag at once.
  final bool pops;
  final Widget child;

  @override
  State<_Tag> createState() => _TagState();
}

class _TagState extends State<_Tag> {
  late final bool _pops = widget.pops && widget.index < _risingRows;

  @override
  Widget build(BuildContext context) => _pops
      ? PopIn(
          delay: Duration(milliseconds: 200 + 60 * widget.index),
          child: widget.child,
        )
      : widget.child;
}

IconData _filterIcon(VaultFilter filter) => switch (filter) {
  VaultFilter.all => Icons.inventory_2_outlined,
  VaultFilter.logins => VaultItemKind.login.icon,
  VaultFilter.cards => VaultItemKind.card.icon,
  VaultFilter.identities => VaultItemKind.identity.icon,
  VaultFilter.keys => VaultItemKind.key.icon,
  VaultFilter.notes => VaultItemKind.note.icon,
  VaultFilter.files => VaultItemKind.file.icon,
  VaultFilter.passkeys => VaultItemKind.passkey.icon,
};

/// Offers, once, to warn before a PGP key expires. Either answer puts it
/// away for good; Settings keeps the switch.
class _RemindersOffer extends StatelessWidget {
  const _RemindersOffer({required this.onAnswer});

  final ValueChanged<bool> onAnswer;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Rise(
        child: Semantics(
          container: true,
          child: GroupCard(
            key: const ValueKey('key-reminders-offer'),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Text(
                      context.t('keys.reminders.offer.title'),
                      style: AppType.body1.copyWith(fontWeight: FontWeight.w600, letterSpacing: 0, color: p.text),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Text(context.t('keys.reminders.offer.body'), style: AppType.body2.copyWith(color: p.textSecondary)),
                  ),
                  const SizedBox(height: 4),
                  // One under the other when the text is too large for both on a line
                  OverflowBar(
                    alignment: MainAxisAlignment.end,
                    overflowAlignment: OverflowBarAlignment.end,
                    spacing: 4,
                    children: [
                      TextButton(onPressed: () => onAnswer(false), child: Text(context.t('keys.reminders.offer.dismiss'))),
                      TextButton(onPressed: () => onAnswer(true), child: Text(context.t('keys.reminders.offer.accept'))),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The key of a row's place in its card, by which the row keeps its state when the list is reordered. A type of its own, so that
/// the row's own key stays the one that finds the row.
class _SlotKey extends ValueKey<String> {
  const _SlotKey(super.value);
}

/// A rounded card of item rows, as [Group] draws one, but built a row at a time as they come into view: a vault can hold
/// thousands. A login's row is its own ([_LoginRow]). A key that needs attention has its tag where the chevron would be, popping
/// in once the row is there. In the PGP group ([pgpGroup]) each row has a "PGP" tile and the key's address and algorithm under
/// its name, and a key that is over is written faint. An SSH key's row, wherever it is listed, has an "SSH" tile and the key's
/// fingerprint, shortened and in the monospace face, under its name; it is read out whole.
class _ItemSliver extends StatefulWidget {
  const _ItemSliver({
    super.key,
    required this.items,
    required this.onOpen,
    required this.copyable,
    required this.onCopy,
    required this.arriving,
    this.appears = false,
    this.pgpGroup = false,
    this.selected,
  });

  final List<VaultListItem> items;
  final ValueChanged<VaultListItem> onOpen;

  /// The ids of the logins whose rows copy a password, and how one is copied.
  final Set<String> copyable;
  final Future<bool> Function(String id) onCopy;

  /// Whether login rows made now rise into place: asked as each is made, which may be long after the card was.
  final bool Function() arriving;

  /// Whether the other rows made with the card rise, as the card shows up.
  final bool appears;
  final bool pgpGroup;

  /// The id of the login whose sheet is beside the list.
  final String? selected;

  @override
  State<_ItemSliver> createState() => _ItemSliverState();
}

class _ItemSliverState extends State<_ItemSliver> {
  /// True until the card has been drawn once.
  var _fresh = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _fresh = false);
  }

  static String _idOf(VaultListItem item) => '${item.kind.name}:${item.id}';

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final items = widget.items;
    const corner = Radius.circular(22);
    const corners = BorderRadius.all(corner);
    // Where each row is now, worked out only when the list has to find one again
    Map<String, int>? places;
    return DecoratedSliver(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: corners,
        border: Border.all(color: p.divider),
      ),
      sliver: DecoratedSliver(
        decoration: BoxDecoration(color: p.paper, borderRadius: corners),
        sliver: SliverList.builder(
          itemCount: items.length,
          findChildIndexCallback: (key) =>
              key is _SlotKey ? (places ??= {for (final (i, item) in items.indexed) _idOf(item): i})[key.value] : null,
          itemBuilder: (context, i) {
            final last = i == items.length - 1;
            // Its own surface, for the row's ink to show on, cut to the card's corners at either end
            return Material(
              key: _SlotKey(_idOf(items[i])),
              type: MaterialType.transparency,
              child: ClipRRect(
                borderRadius: BorderRadius.vertical(top: i == 0 ? corner : Radius.zero, bottom: last ? corner : Radius.zero),
                clipBehavior: i == 0 || last ? Clip.antiAlias : Clip.none,
                child: _row(context, i),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _row(BuildContext context, int i) {
    final item = widget.items[i];
    final pgpGroup = widget.pgpGroup;
    if (item.kind == VaultItemKind.login) {
      return _LoginRow(
        key: ValueKey(_idOf(item)),
        item: item,
        index: i,
        rises: i < _risingRows && widget.arriving(),
        selected: item.id == widget.selected,
        onOpen: () => widget.onOpen(item),
        onCopy: widget.copyable.contains(item.id) ? () => widget.onCopy(item.id) : null,
      );
    }
    return _Rising(
      rises: widget.appears && _fresh && i < _risingRows,
      child: GroupRow(
        key: ValueKey(_idOf(item)),
        first: i == 0,
        icon: pgpGroup
            ? const Text('PGP')
            : item.kind == VaultItemKind.contact
            ? Text(contactInitials(item.title))
            : item.isSsh
            ? Text(context.t('keys.ssh.tile'))
            : Icon(item.kind.icon),
        accent: pgpGroup && !(item.standing?.standing.isOver ?? false),
        muted: pgpGroup && (item.standing?.standing.isOver ?? false),
        primary: item.title,
        secondary: pgpGroup ? item.pgpLine ?? item.subtitle : item.subtitle,
        secondaryStyle: item.unchecked
            ? TextStyle(color: context.palette.warning)
            : item.fingerprint == null
            ? null
            : AppType.mono(),
        secondarySemanticsLabel: item.fingerprint,
        tag: item.tagTone != null && item.tag != null
            ? _Tag(
                index: i,
                pops: widget.arriving(),
                child: StatusTag(label: item.tag!, tone: item.tagTone!),
              )
            : item.cardTag == null && (item.standing == null || item.tag == null) && !item.version6
            ? null
            : _Tag(
                index: i,
                pops: widget.arriving(),
                // The row caps its tag slot, so the badges wrap onto a second line rather than overflow
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    if (item.cardTag != null) const KeyOnCardTag(),
                    if (item.standing != null && item.tag != null) KeyStandingTag(standing: item.standing!),
                    if (item.version6) const AccentTag(key: ValueKey('v6'), label: 'v6'),
                  ],
                ),
              ),
        onTap: () => widget.onOpen(item),
      ),
    );
  }
}

/// A row that rises into place when it is made, if [rises] says so then; later rebuilds don't take it back.
class _Rising extends StatefulWidget {
  const _Rising({required this.rises, required this.child});

  final bool rises;
  final Widget child;

  @override
  State<_Rising> createState() => _RisingState();
}

class _RisingState extends State<_Rising> {
  late final bool _rises = widget.rises;

  @override
  Widget build(BuildContext context) => _rises ? Rise(child: widget.child) : widget.child;
}

/// A login's row: the tile of the service it is named after, its name and username, its tag, and a button that copies its
/// password, when [onCopy] gives one. A copy lights the row and turns the button to a check for a moment, as a code's row does.
class _LoginRow extends StatefulWidget {
  const _LoginRow({
    super.key,
    required this.item,
    required this.index,
    required this.rises,
    required this.selected,
    required this.onOpen,
    required this.onCopy,
  });

  final VaultListItem item;

  /// Position in its card, for the staggered entrance and the hairline above.
  final int index;

  /// Whether the row rises into place when it is made; read once.
  final bool rises;

  /// Whether its sheet is beside the list, which lights the row.
  final bool selected;
  final VoidCallback onOpen;
  final Future<bool> Function()? onCopy;

  @override
  State<_LoginRow> createState() => _LoginRowState();
}

class _LoginRowState extends State<_LoginRow> {
  final _copied = Flash(_copiedFor);
  late final bool _rises = widget.rises;

  @override
  void dispose() {
    _copied.dispose();
    super.dispose();
  }

  Future<void> _copy() async {
    if (await widget.onCopy!() && mounted) _copied.trigger();
  }

  @override
  Widget build(BuildContext context) {
    final b = context.bmc;
    final item = widget.item;
    final reduced = Motion.reduced(context);
    // A narrow phone, or large text, has no room for the tag beside the name and the button
    final narrow = MediaQuery.sizeOf(context).width < 380 || MediaQuery.textScalerOf(context).scale(10) > 13;
    final row = ValueListenableBuilder<bool>(
      valueListenable: _copied,
      builder: (context, copied, _) => AnimatedContainer(
        duration: reduced ? Duration.zero : const Duration(milliseconds: 450),
        curve: Ease.standard,
        decoration: BoxDecoration(
          color: copied || widget.selected ? b.accentSoft : b.accentSoft.withValues(alpha: 0),
          borderRadius: BorderRadius.circular(20),
        ),
        child: GroupRow(
          first: widget.index == 0,
          leading: ServiceTile(name: item.title),
          primary: item.title,
          secondary: item.subtitle,
          tag: item.tagTone != null && item.tag != null
              ? _Tag(
                  index: widget.index,
                  pops: _rises,
                  child: StatusTag(label: item.tag!, tone: item.tagTone!),
                )
              : null,
          tagBelow: narrow,
          selected: widget.selected,
          onTap: widget.onOpen,
          action: widget.onCopy == null
              ? null
              : IconButton(
                  onPressed: () => unawaited(_copy()),
                  tooltip: context.t('vault.login.copy', {'name': item.title}),
                  style: IconButton.styleFrom(
                    foregroundColor: b.accentText,
                    fixedSize: const Size.square(48),
                    minimumSize: const Size.square(48),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  icon: copied ? const PopIn(child: Icon(Icons.check_rounded, size: 20)) : const Icon(Icons.content_copy_rounded, size: 20),
                ),
        ),
      ),
    );
    if (!_rises) return row;
    return Rise(
      duration: const Duration(milliseconds: 550),
      delay: Duration(milliseconds: widget.index * 45 + 60),
      child: row,
    );
  }
}
