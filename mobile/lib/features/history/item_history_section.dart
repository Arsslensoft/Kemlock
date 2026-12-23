// The "History" section of an item's sheet (kemlock-core docs/item-history.md): the earlier versions the item keeps inside its own
// encrypted body, newest first, each with its date, what differs from the item now, and Restore. A version that lost a sync
// reads "Changed on two devices at once". A secret in a version is masked until the eye shows it, as a password is on its sheet,
// and a grant of "passwords hidden" in a space hides them for good. Every sheet of an item puts this after its linked items, as
// one widget call.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:kemlock_core/features/sync/sync_merge.dart' show Lists;
import 'package:kemlock_core/models/item_history.dart';
import 'package:kemlock_core/vault/item_links.dart' show entriesOf;
import 'package:material_ui/material_ui.dart';

import '../../core/toasts.dart';
import '../../i18n/messages.dart';
import '../../models/vault_entry.dart';
import '../../platform/secret_clipboard.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import '../lock/gate_widgets.dart';
import '../settings/prefs.dart';
import '../spaces/hidden_passwords.dart';
import '../vault/owner_check.dart';

/// What a hidden value shows.
const _dots = '••••••••••';

/// The message ids of the fields a version names; any other key (an unknown field another app wrote) shows as it is written.
const _fieldIds = {
  'name': 'history.field.name',
  'title': 'history.field.title',
  'username': 'history.field.username',
  'password': 'history.field.password',
  'websites': 'history.field.websites',
  'uris': 'history.field.websites',
  'urls': 'history.field.websites',
  'note': 'history.field.note',
  'notes': 'history.field.note',
  'text': 'history.field.text',
  'accountId': 'history.field.accountId',
  'linkedLoginId': 'history.field.linkedLoginId',
  'piv': 'history.field.piv',
  'cardholder': 'history.field.cardholder',
  'number': 'history.field.number',
  'brand': 'history.field.brand',
  'expMonth': 'history.field.expMonth',
  'expYear': 'history.field.expYear',
  'code': 'history.field.code',
  'pin': 'history.field.pin',
  'validFromMonth': 'history.field.validFromMonth',
  'validFromYear': 'history.field.validFromYear',
  'givenName': 'history.field.givenName',
  'middleName': 'history.field.middleName',
  'familyName': 'history.field.familyName',
  'company': 'history.field.company',
  'email': 'history.field.email',
  'phone': 'history.field.phone',
  'birthDate': 'history.field.birthDate',
  'address': 'history.field.address',
  'documents': 'history.field.documents',
  'public': 'history.field.public',
  'file': 'history.field.file',
};

/// The name a person reads for the field [key] of a version: its message, a custom field's own name, or the key itself.
String fieldLabel(BuildContext context, String key) {
  if (key.startsWith('fields:')) {
    // `fields:<name>` or `fields:<name>#<n>` for a second field of the same name
    final name = key.substring('fields:'.length);
    final hash = name.lastIndexOf('#');
    return hash > 0 && int.tryParse(name.substring(hash + 1)) != null ? name.substring(0, hash) : name;
  }
  final id = _fieldIds[key];
  return id == null ? key : context.t(id);
}

/// [change] with a link to another item said by that item's name, since its id tells a person nothing; [gone] stands for
/// an item the vault no longer holds. Any other field is as it is.
VersionChange namedLink(VersionChange change, VaultState vault, {required String gone}) {
  if (change.key != 'accountId' && change.key != 'linkedLoginId') return change;
  String? name(String? id) {
    if (id == null || id.isEmpty) return id;
    if (change.key == 'accountId') {
      final account = vault.allAccounts.where((account) => account.id == id).firstOrNull;
      if (account == null) return gone;
      return account.issuer.isNotEmpty ? account.issuer : account.label;
    }
    return vault.allLogins.where((login) => login.id == id).firstOrNull?.name ?? gone;
  }

  return VersionChange(key: change.key, kind: change.kind, before: name(change.before), after: name(change.after), secret: change.secret);
}

/// The History row of [entry]'s sheet: how many earlier versions it keeps, opening them. Shows nothing while there are none.
/// [onRestored] runs once a version is restored and the history sheet is closed: a screen that holds a copy of the item in a
/// form closes it, since the copy is now out of date.
class ItemHistorySection extends ConsumerWidget {
  const ItemHistorySection({super.key, required this.entry, this.onRestored});

  /// The item whose sheet this is.
  final VaultEntry<Object?> entry;
  final VoidCallback? onRestored;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final held = _heldEntry(ref.watch(vaultControllerProvider).lists, entry);
    final versions = versionsOf(held);
    if (versions.isEmpty) {
      return const SizedBox.shrink();
    }
    final conflicts = versions.any((version) => version.conflict);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        Group(
          children: [
            GroupRow(
              key: const ValueKey('item-history-row'),
              first: true,
              icon: const Icon(Icons.history_rounded),
              primary: context.t('history.title'),
              secondary: context.t('history.section.versions', {'count': versions.length}),
              tag: conflicts ? AccentTag(label: context.t('history.conflict.tag')) : null,
              onTap: () => unawaited(showItemHistorySheet(context, held, onRestored: onRestored)),
            ),
          ],
        ),
      ],
    );
  }
}

/// The copy of [entry] the vault holds now, of its kind and id; [entry] itself when it holds none.
VaultEntry<Object?> _heldEntry(Lists lists, VaultEntry<Object?> entry) {
  for (final other in entriesOf(lists)) {
    if (other.runtimeType == entry.runtimeType && other.id == entry.id) {
      return other;
    }
  }
  return entry;
}

/// Opens the earlier versions of [entry] in a bottom sheet.
Future<void> showItemHistorySheet(BuildContext context, VaultEntry<Object?> entry, {VoidCallback? onRestored}) => showAppBottomSheet<void>(
  context,
  label: context.t('history.title'),
  builder: (_) => ItemHistorySheet(entry: entry, onRestored: onRestored),
);

/// The earlier versions of an item, newest first. Each opens to what differs from the item now, with its secrets masked, and to
/// Restore, which asks first.
class ItemHistorySheet extends ConsumerStatefulWidget {
  const ItemHistorySheet({super.key, required this.entry, this.onRestored});

  final VaultEntry<Object?> entry;
  final VoidCallback? onRestored;

  @override
  ConsumerState<ItemHistorySheet> createState() => _ItemHistorySheetState();
}

class _ItemHistorySheetState extends ConsumerState<ItemHistorySheet> {
  // By the version itself, never its place: a sync puts new versions in front while the sheet is open
  ItemVersion? _open;

  /// The secrets shown, by version and field key.
  final _shown = <(ItemVersion, String)>{};

  Future<bool> _mayReveal() async {
    if (!ref.read(prefsProvider).askBeforeSecret) return true;
    final reason = context.t('history.reveal.confirm');
    return ref.read(ownerCheckProvider)(context, ref, reason);
  }

  Future<void> _toggle((ItemVersion, String) id) async {
    if (!_shown.contains(id) && !await _mayReveal()) return;
    if (mounted) setState(() => _shown.contains(id) ? _shown.remove(id) : _shown.add(id));
  }

  /// Copies a secret of an earlier version, asked about as a reveal is unless it shows already.
  Future<void> _copy(VaultEntry<Object?> held, (ItemVersion, String) id, String text) async {
    final session = ref.read(vaultControllerProvider).session;
    if (!_shown.contains(id) && !await _mayReveal()) return;
    if (!mounted) return;
    // The vault may have locked, or a space hidden the item's passwords, by the answer
    final state = ref.read(vaultControllerProvider);
    if (!state.isUnlocked || state.session != session || ref.read(hiddenPasswordsProvider).hides(held)) return;
    if (await ref.read(secretClipboardProvider).copy(text) && mounted) {
      ref.read(toastsProvider.notifier).show(context.t('history.copied'));
    }
  }

  Future<void> _restore(ItemVersion version) async {
    final confirmed = await showConfirmDialog(
      context,
      icon: const Icon(Icons.history_rounded),
      title: context.t('history.restore.title'),
      body: Text(context.t('history.restore.body')),
      confirmLabel: context.t('history.restore.confirm'),
      cancelLabel: context.t('history.cancel'),
      danger: false,
    );
    if (!confirmed || !mounted) return;
    // Where the chosen version is now; it may be gone
    final held = _heldEntry(ref.read(vaultControllerProvider).lists, widget.entry);
    final index = versionsOf(held).indexOf(version);
    if (index < 0) return;
    final restored = await ref.read(vaultControllerProvider.notifier).restoreItemVersion(held, index);
    if (!restored || !mounted) return;
    final toasts = ref.read(toastsProvider.notifier);
    final message = context.t('history.restored');
    Navigator.of(context).pop();
    toasts.show(message);
    widget.onRestored?.call();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final b = context.bmc;
    final held = _heldEntry(ref.watch(vaultControllerProvider).lists, widget.entry);
    final versions = versionsOf(held);
    final hidden = ref.watch(hiddenPasswordsProvider.select((spaces) => spaces.hides(held)));
    final canRestore = ref.watch(hiddenPasswordsProvider.select((spaces) => spaces.canEdit(held)));
    final locale = Localizations.localeOf(context).toLanguageTag();
    final format = DateFormat.yMMMd(locale).add_Hm();
    String when(ItemVersion version) => format.format(DateTime.fromMillisecondsSinceEpoch(version.at));

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DialogHeading(icon: const Icon(Icons.history_rounded), title: context.t('history.title')),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
                  child: Text(context.t('history.intro'), style: AppType.caption.copyWith(color: b.faint)),
                ),
                if (versions.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(context.t('history.empty'), style: AppType.body1.copyWith(color: p.textSecondary)),
                  ),
                for (final (i, version) in versions.indexed) ...[
                  Group(
                    children: [
                      GroupRow(
                        key: ValueKey('history-version:$i'),
                        first: true,
                        icon: Icon(version.conflict ? Icons.call_split_rounded : Icons.history_rounded),
                        primary: when(version),
                        secondary: version.conflict ? context.t('history.conflict') : null,
                        value: Icon(_open == version ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: b.faint),
                        onTap: () => setState(() => _open = _open == version ? null : version),
                      ),
                      if (_open == version) ..._details(context, held, version, i, hidden: hidden, canRestore: canRestore),
                    ],
                  ),
                  const SizedBox(height: 8),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _details(
    BuildContext context,
    VaultEntry<Object?> held,
    ItemVersion version,
    int index, {
    required bool hidden,
    required bool canRestore,
  }) {
    final p = context.palette;
    final b = context.bmc;
    final changes = changesSince(held, version);
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 4),
        child: Text(
          changes.isEmpty ? context.t('history.same') : context.t('history.differs'),
          style: AppType.caption.copyWith(color: b.faint),
        ),
      ),
      for (final change in changes)
        Padding(
          key: ValueKey('history-change:$index:${change.key}'),
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
          child: _ChangeView(
            label: fieldLabel(context, change.key),
            change: namedLink(change, ref.read(vaultControllerProvider), gone: context.t('history.linkedGone')),
            hidden: hidden,
            shown: _shown.contains((version, change.key)),
            onToggle: () => unawaited(_toggle((version, change.key))),
            onCopy: () => unawaited(_copy(held, (version, change.key), change.before ?? '')),
          ),
        ),
      if (canRestore)
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
          child: OutlinedButton(
            key: ValueKey('history-restore:$index'),
            style: largeButtonStyle,
            onPressed: () => unawaited(_restore(version)),
            child: Text(context.t('history.restore')),
          ),
        )
      else
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
          child: Text(context.t('history.readOnly'), style: AppType.caption.copyWith(color: p.textSecondary)),
        ),
    ];
  }
}

/// One field that differs: its name, how it stood in the version, and how it stands now. A secret shows masked, with Show and
/// Copy for the version's value only (the item's own sheet shows the value it has now); a space that hides passwords shows
/// neither.
class _ChangeView extends StatelessWidget {
  const _ChangeView({
    required this.label,
    required this.change,
    required this.hidden,
    required this.shown,
    required this.onToggle,
    required this.onCopy,
  });

  final String label;
  final VersionChange change;
  final bool hidden;
  final bool shown;
  final VoidCallback onToggle;
  final VoidCallback onCopy;

  /// How the item stands now, in words.
  String _now(BuildContext context, String? now, {required bool secret}) {
    if (change.kind == ChangeKind.removed) return context.t('history.removed');
    if (secret) return context.t('history.secretNow');
    return now == null || now.isEmpty ? context.t('history.empty.value') : now;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final b = context.bmc;
    final secret = change.secret;
    final reveal = shown && !hidden;
    final then = change.before;
    final now = change.after;

    Widget line(String caption, String text, {bool mono = false, Widget? control}) => Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 64,
          child: Text(caption, style: AppType.caption.copyWith(color: b.faint)),
        ),
        Expanded(
          child: Text(
            text,
            style: (mono ? AppType.mono() : AppType.body2).copyWith(color: p.text),
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        ?control,
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          style: AppType.body2.copyWith(color: p.textSecondary, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 2),
        line(
          context.t('history.then'),
          secret && then != null && then.isNotEmpty
              ? (reveal ? then : _dots)
              : (then == null || then.isEmpty ? context.t('history.empty.value') : then),
          mono: secret,
          control: secret && !hidden && then != null && then.isNotEmpty
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RevealPasswordButton(shown: shown, onPressed: onToggle),
                    IconButton(tooltip: context.t('history.copy'), icon: const Icon(Icons.copy_rounded, size: 20), onPressed: onCopy),
                  ],
                )
              : null,
        ),
        // The value now is never repeated for a secret: its own row on the item's sheet shows it
        line(context.t('history.now'), _now(context, now, secret: secret)),
      ],
    );
  }
}
