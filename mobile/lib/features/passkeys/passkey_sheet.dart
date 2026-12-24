import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../models/json.dart';
import '../../models/passkey.dart';
import '../../ui/ui.dart';
import '../../vault/new_ids.dart';
import '../../vault/vault_controller.dart';
import '../accounts/tag_input.dart';
import '../fields/unsaved_guard.dart';
import '../links/linked_items_section.dart';
import '../spaces/hidden_passwords.dart';
import '../spaces/read_only_notice.dart';
import '../spaces/space_passkey_access.dart' show noPasskeyUsePolicy;
import '../spaces/space_policies.dart' show shortSpaceId;
import '../spaces/space_policies_provider.dart';
import '../spaces/space_scope.dart' show serverSpaceUuidOrNull;
import '../sync/space_picker.dart';
import '../sync/sync_merge.dart' show canonical;
import '../sync/sync_store.dart';

/// Opens a passkey from the Vault tab.
Future<void> showPasskeySheet(BuildContext context, Passkey passkey) => showAppBottomSheet<void>(
  context,
  label: passkey.displayName,
  builder: (_) => PasskeySheet(passkeyId: passkey.id),
  // Edited in place, so modal: opening another item, another tab or a turned tablet would drop what was typed
  enableDrag: false,
);

/// A passkey: the site and account it signs in to and when it was made,
/// which can't change, and a label, note and tags that can. Its key is
/// never shown, and nothing here offers it. Deleting it warns first, and
/// the toast that follows has Undo.
///
/// A passkey may be moved into a shared space like any other item, after a warning that everyone in the space who can see it can sign
/// in as the person on the site. In a space it follows the member's rights: a read-only member can use it and not change it, and
/// where the space closed its passkeys it is listed and not offered to sign in.
class PasskeySheet extends ConsumerStatefulWidget {
  const PasskeySheet({super.key, required this.passkeyId});

  final String passkeyId;

  @override
  ConsumerState<PasskeySheet> createState() => _PasskeySheetState();
}

class _PasskeySheetState extends ConsumerState<PasskeySheet> {
  /// The item's id now: one that changes owner may be given a new one.
  String get _id => _at = ref.read(newIdsProvider.notifier).current(_at);

  /// Where [_id] last led. Once followed to a new name, it isn't taken back by another item under the old one.
  late String _at = widget.passkeyId;

  late final Passkey? _initial = ref.read(vaultControllerProvider).passkeys.firstWhereOrNull((p) => p.id == _id);
  late final _label = TextEditingController(text: _initial?.label ?? '');
  late final _note = TextEditingController(text: _initial?.note ?? '');
  late var _tags = <String>[...?_initial?.tags];
  late String? _spaceId = _initial?.spaceId;

  /// The collection picked in [_spaceId], passed with the save of this passkey alone.
  CollectionPick? _collection;

  /// Why the passkey can't be saved as it is, when it can't.
  String? _error;

  /// The passkey as the form gave it when it opened: only what the person changes from it is saved over the vault's.
  Passkey? _opened;

  @override
  void initState() {
    super.initState();
    _label.addListener(() => setState(() {}));
    _note.addListener(() => setState(() {}));
    if (_initial case final initial?) _opened = _edited(initial);
  }

  @override
  void dispose() {
    _label.dispose();
    _note.dispose();
    super.dispose();
  }

  Passkey _edited(Passkey passkey) {
    final label = _label.text.trim();
    final note = _note.text.trim();
    final edited = passkey.copyWith(
      label: label.isEmpty ? unset : label,
      note: note.isEmpty ? unset : note,
      tags: _tags.isEmpty ? unset : [..._tags],
    );
    return (_spaceId ?? '') == (passkey.spaceId ?? '') ? edited : edited.inSpace(_spaceId);
  }

  /// What to call the space [id]: its name, or the start of its id.
  String _spaceLabel(String id) =>
      spaceName(ref.read(syncProvider).settings, id) ??
      ref.read(spacePoliciesProvider).nameOf(id) ??
      ref.read(syncProvider).spaceNames.spaces[id] ??
      shortSpaceId(id);

  /// Whether the verified chain of the space [id] has `noPasskeyUse` on: nobody signs in with its passkeys, so one moved into it
  /// could never be used. A space whose chain isn't read here (a WebDAV space has none) is not refused.
  bool _closesPasskeys(String id) {
    final spaces = ref.read(spacePoliciesProvider).spaces;
    final hold = spaces[id] ?? spaces[serverSpaceUuidOrNull(id)];
    return hold != null && hold.on(noPasskeyUsePolicy);
  }

  Future<void> _save(Passkey passkey) async {
    final moving = (_spaceId ?? '') != (passkey.spaceId ?? '');
    if (moving) {
      // A key this member may not be given must not leave its space, into the vault or another space, where it would be theirs
      if (!ref.read(hiddenPasswordsProvider).canExportPasskeyKey(passkey)) {
        setState(() {
          _spaceId = passkey.spaceId;
          _error = context.t('passkeys.move.keyKept', {'space': _spaceLabel(passkey.spaceId ?? '')});
        });
        return;
      }
      // And a space that closed its passkeys to sign-in would hold one nobody can use
      final into = _spaceId;
      if (into != null && into.isNotEmpty && _closesPasskeys(into)) {
        setState(() => _error = context.t('passkeys.move.closed', {'space': _spaceLabel(into)}));
        return;
      }
    }
    if (_error != null) setState(() => _error = null);
    // Moving it into a space gives every member who can see it the right to sign in as the person: ask first
    final into = _spaceId;
    if (into != null && into.isNotEmpty && into != passkey.spaceId) {
      final confirmed = await showConfirmDialog(
        context,
        icon: const Icon(Icons.group_outlined),
        title: context.t('passkeys.share.title'),
        body: Text(context.t('passkeys.share.body', {'site': passkey.rpId, 'space': _spaceLabel(into)})),
        confirmLabel: context.t('passkeys.share.confirm'),
        cancelLabel: context.t('export.cancel'),
      );
      if (!confirmed || !mounted) return;
    }
    final saved = await ref
        .read(vaultControllerProvider.notifier)
        .updatePasskey(_edited(passkey), from: _initial, opened: _opened, collection: _collection);
    if (saved && mounted) closeSaved(context);
  }

  Future<void> _delete(Passkey passkey) async {
    final confirmed = await showConfirmDialog(
      context,
      icon: const Icon(Icons.delete_outline_rounded),
      title: context.t('passkeys.delete.title'),
      body: Text(context.t('passkeys.delete.body', {'site': passkey.rpId})),
      confirmLabel: context.t('passkeys.delete.confirm'),
      cancelLabel: context.t('export.cancel'),
    );
    if (!confirmed || !mounted) return;
    Navigator.of(context).pop();
    await ref.read(vaultControllerProvider.notifier).deletePasskey(passkey);
  }

  @override
  Widget build(BuildContext context) => UnsavedGuard(changed: _unsaved, child: _form(context));

  bool _unsaved() {
    final initial = _initial;
    final opened = _opened;
    return initial != null && opened != null && canonical(_edited(initial).toJson()) != canonical(opened.toJson());
  }

  Widget _form(BuildContext context) {
    ref.watch(newIdsProvider);
    final p = context.palette;
    // Read before the watch: a selector may not use a ref
    final id = _at = followedId(ref, _at);
    final passkey = ref.watch(vaultControllerProvider.select((state) => state.passkeys.firstWhereOrNull((p) => p.id == id)));
    if (passkey == null) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text(context.t('passkeys.missing'), style: AppType.body1.copyWith(color: p.textSecondary)),
      );
    }
    final locale = Localizations.localeOf(context).toLanguageTag();
    final changed = _edited(passkey) != passkey;
    final access = ref.watch(hiddenPasswordsProvider);
    // A member who may only use a space's passkey can't change or delete it
    final editable = access.canEdit(passkey);
    final shared = passkey.spaceId != null && passkey.spaceId!.isNotEmpty;
    final usable = access.canUsePasskey(passkey);
    final allTags = {for (final other in ref.watch(vaultControllerProvider.select((state) => state.passkeys))) ...?other.tags}.toList()
      ..sort();

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DialogHeading(icon: const Icon(Icons.fingerprint_rounded), title: passkey.displayName),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Group(
                  children: [
                    GroupRow(
                      first: true,
                      icon: const Icon(Icons.language_rounded),
                      primary: context.t('passkeys.site'),
                      value: Text(passkey.rpName == null ? passkey.rpId : '${passkey.rpName} · ${passkey.rpId}'),
                    ),
                    GroupRow(
                      icon: const Icon(Icons.person_outline_rounded),
                      primary: context.t('passkeys.user'),
                      value: Text(passkey.userName),
                    ),
                    if (passkey.userDisplayName case final name? when name.isNotEmpty)
                      GroupRow(icon: const Icon(Icons.badge_outlined), primary: context.t('passkeys.displayName'), value: Text(name)),
                    GroupRow(
                      icon: const Icon(Icons.event_outlined),
                      primary: context.t('passkeys.created'),
                      value: Text(DateFormat.yMMMd(locale).format(DateTime.fromMillisecondsSinceEpoch(passkey.addedAt))),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(context.t('passkeys.keyHidden'), style: AppType.caption.copyWith(color: p.textSecondary)),
                if (shared) ...[
                  const SizedBox(height: 12),
                  AppAlert(
                    key: const ValueKey('passkey-shared'),
                    severity: usable ? AlertSeverity.warning : AlertSeverity.info,
                    child: Text(
                      usable
                          ? context.t('passkeys.shared', {'space': _spaceLabel(passkey.spaceId!), 'site': passkey.rpId})
                          : context.t('passkeys.shared.closed', {'space': _spaceLabel(passkey.spaceId!)}),
                    ),
                  ),
                  if (!editable) ...[
                    const SizedBox(height: 8),
                    AppAlert(
                      key: const ValueKey('passkey-read-only'),
                      severity: AlertSeverity.info,
                      child: Text(context.t('passkeys.shared.readOnly')),
                    ),
                  ],
                ],
                const SizedBox(height: 18),
                TextField(
                  enabled: editable,
                  enableIMEPersonalizedLearning: false,
                  controller: _label,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(labelText: context.t('passkeys.label'), hintText: passkey.rpName ?? passkey.rpId),
                ),
                const SizedBox(height: 14),
                TextField(
                  enabled: editable,
                  enableIMEPersonalizedLearning: false,
                  controller: _note,
                  minLines: 2,
                  maxLines: 6,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(labelText: context.t('passkeys.note'), alignLabelWithHint: true),
                ),
                const SizedBox(height: 14),
                if (editable) TagInput(value: _tags, onChanged: (tags) => setState(() => _tags = tags), suggestions: allTags),
                // Taken home, the form must no longer name the space, or saving would put the item back there
                SpaceGoneNotice(
                  entry: passkey,
                  moved: () => setState(() {
                    _spaceId = null;
                    _opened = _opened?.inSpace(null);
                  }),
                ),
                // Anyone who may change the passkey may move it into a space, or take it back out, unless its key is one they may not be
                // given: moving it would hand it to them
                if (editable && access.canExportPasskeyKey(passkey)) ...[
                  const SizedBox(height: 14),
                  SpacePicker(
                    entryId: _id,
                    value: _spaceId,
                    picked: _collection,
                    onChanged: (id, picked) => setState(() {
                      _spaceId = id;
                      _collection = picked;
                      _error = null;
                    }),
                  ),
                ] else if (editable && shared) ...[
                  const SizedBox(height: 14),
                  AppAlert(
                    key: const ValueKey('passkey-key-kept'),
                    severity: AlertSeverity.info,
                    child: Text(context.t('passkeys.move.keyKept', {'space': _spaceLabel(passkey.spaceId!)})),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 14),
                  AppAlert(key: const ValueKey('passkey-move-error'), severity: AlertSeverity.error, child: Text(_error!)),
                ],
                LinkedItemsSection(entry: passkey),
                const SizedBox(height: 8),
                if (editable)
                  Group(
                    children: [
                      GroupRow(
                        first: true,
                        icon: const Icon(Icons.delete_outline_rounded),
                        primary: context.t('passkeys.delete'),
                        danger: true,
                        onTap: () => unawaited(_delete(passkey)),
                      ),
                    ],
                  ),
                const SizedBox(height: 16),
                FilledButton(
                  style: largeButtonStyle,
                  onPressed: changed && editable ? () => unawaited(_save(passkey)) : null,
                  child: Text(context.t('passkeys.save')),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
