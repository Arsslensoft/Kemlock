import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import '../spaces/hidden_passwords.dart';
import '../spaces/space_choices.dart';
import '../spaces/space_overview.dart' show shortId;
import '../spaces/space_scope.dart' show serverSpaceUuidOrNull;
import 'sync.dart';
import 'sync_store.dart';

/// The space a [SpacePicker] was set to, and the collection picked in it when it was a server space's.
typedef SpaceChanged = void Function(String? space, CollectionPick? picked);

/// The menu's value for the vault's own entries, which have no space id.
const _mine = '__mine__';

/// Between a space's id and a collection's in a menu value: in neither of them.
const _at = '|';

/// Where an item lives: the vault itself or a shared space, ported from `SpacePicker.tsx`. [onChanged] gets the space's
/// id, or null for the vault's own entries. Besides the WebDAV spaces it offers each collection of a server space this
/// account may write in: the one picked goes to [onChanged] too, for the form to hold, show ([picked]) and pass with the
/// save of its item.
///
/// It shows only when there's a space to pick, or when the entry is already
/// in one so it can be taken back out; otherwise it takes no room. An entry
/// in a space this vault has left shows "A space you left", which can't be
/// picked again; picking "Just me" brings the entry home.
///
/// ```dart
/// SpacePicker(
///   value: _spaceId,
///   picked: _picked,
///   onChanged: (id, picked) => setState(() {
///     _spaceId = id;
///     _picked = picked;
///   }),
/// )
/// ```
class SpacePicker extends ConsumerStatefulWidget {
  const SpacePicker({super.key, required this.value, required this.onChanged, this.picked, this.entryId, this.small = false});

  /// The item being edited, null for one being added: a saved item of a server space may be moved between its collections.
  final String? entryId;

  /// The entry's space id, or null when it's the vault's own.
  final String? value;
  final SpaceChanged onChanged;

  /// The collection the form holds, as [onChanged] last gave it.
  final CollectionPick? picked;

  /// The compact field (MUI's `size="small"`), as on a backup-code card.
  final bool small;

  @override
  ConsumerState<SpacePicker> createState() => _SpacePickerState();
}

class _SpacePickerState extends ConsumerState<SpacePicker> {
  /// Where the item was as the form opened: it isn't moved between the collections of that space here.
  String? _original;

  /// What the menu showed last, by value.
  var _labels = const <String, String>{};
  var _selected = _mine;

  /// Starts the field again, as after a move that was cancelled.
  var _generation = 0;

  @override
  void initState() {
    super.initState();
    _original = widget.value;
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(syncProvider.select((sync) => sync.settings));
    final spaces = settings?.spaces ?? const <Space>[];
    final current = widget.value == null || widget.value!.isEmpty ? null : widget.value;
    // What a run of this unlock reported, over what the last ones stored
    final holds = {
      ...?ref.watch(storedSpaceHoldsProvider).value,
      ...ref.watch(hiddenPasswordsProvider.select((hidden) => hidden.spaces)),
    };
    final writable = writableCollections(holds);
    if (spaces.isEmpty && writable.isEmpty && current == null) return const SizedBox.shrink();
    final names = writable.isEmpty ? null : ref.watch(serverSpaceNamesProvider).value;

    // A WebDAV space moved to the server keeps its id on this phone; it is offered by its collections
    final moved = {
      for (final space in spaces)
        ?serverSpaceUuidOrNull(space.id): space,
    };
    final served = {for (final choice in writable) moved[choice.space]?.id ?? choice.space};
    String nameOf(String id) => spaces.firstWhereOrNull((space) => space.id == id)?.name ?? names?.spaces[id] ?? shortId(id);

    final options = <String, String>{
      for (final space in spaces)
        if (!served.contains(space.id)) space.id: space.name,
      for (final choice in writable)
        if ((moved[choice.space]?.id ?? choice.space) case final id when id != _original)
          '$id$_at${choice.collection}': choice.alone
              ? nameOf(id)
              : '${nameOf(id)} · ${names?.collections[choice.collection] ?? shortId(choice.collection)}',
    };
    var selected = current ?? _mine;
    // A saved item of a server space: the other collections of that space it may be moved to, with edit on both
    final entryId = widget.entryId;
    if (current != null && current == _original && entryId != null) {
      final uuid = serverSpaceUuidOrNull(current);
      final at = holds[uuid]?.collections[entryId];
      final here = [for (final choice in writable) if (choice.space == uuid) choice.collection];
      if (at != null && here.contains(at) && here.length > 1) {
        String labelOf(String collection) => '${nameOf(current)} · ${names?.collections[collection] ?? shortId(collection)}';
        selected = '$current$_at$at';
        for (final collection in here) {
          options['$current$_at$collection'] = labelOf(collection);
        }
      }
    }
    if (current != null && selected == current) {
      final pick = widget.picked;
      final picked = pick != null && pick.space == current ? '$current$_at${pick.collection}' : null;
      if (picked != null && options.containsKey(picked)) {
        selected = picked;
      } else if (served.contains(current) || spaces.any((space) => space.id == current)) {
        options[current] = nameOf(current);
      }
    }
    _labels = options;
    _selected = selected;
    final left = current != null && selected == current && !options.containsKey(current);

    final p = context.palette;
    final b = context.bmc;
    Widget label(String text) => Text(text, maxLines: 1, overflow: TextOverflow.ellipsis);
    // Aligned, the menu opens as wide as the field and its items line up with the field's text.
    return ButtonTheme(
      alignedDropdown: true,
      child: DropdownButtonFormField<String>(
        // The field keeps its own selection; a new value from outside starts it again.
        key: ValueKey((selected, _generation)),
        initialValue: selected,
        isExpanded: true,
        // As tall as the text, so the field is as tall as a text field
        isDense: true,
        borderRadius: BorderRadius.circular(appRadius),
        dropdownColor: b.raised,
        style: AppType.body1.copyWith(color: p.text),
        icon: const Icon(Icons.expand_more_rounded),
        decoration: InputDecoration(
          labelText: context.t('spaces.picker.label'),
          isDense: widget.small,
          contentPadding: widget.small ? const EdgeInsets.symmetric(horizontal: 14, vertical: 8.5) : null,
        ),
        items: [
          DropdownMenuItem(value: _mine, child: label(context.t('spaces.picker.mine'))),
          for (final MapEntry(:key, :value) in options.entries) DropdownMenuItem(value: key, child: label(value)),
          if (left) DropdownMenuItem(value: current, enabled: false, child: label(context.t('spaces.picker.left'))),
        ],
        onChanged: _picked,
      ),
    );
  }

  /// Moves the saved item to [collection] of its space, once the person says so: at once, as who can see it follows.
  Future<void> _move(String space, String collection, String name) async {
    final entryId = widget.entryId!;
    final sync = ref.read(syncProvider.notifier);
    final hidden = ref.read(hiddenPasswordsProvider.notifier);
    final session = ref.read(vaultControllerProvider).session;
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(context.t('spaces.picker.moveBody', {'name': name})),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(context.t('addAccount.cancel'))),
          TextButton(
            key: const ValueKey('space-move-collection'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.t('spaces.picker.move')),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (sure != true || session == null) {
      setState(() => _generation++);
      return;
    }
    await sync.placeInScope(space, {entryId: collection}, session);
    hidden.place(serverSpaceUuidOrNull(space) ?? space, {entryId: collection});
    if (!mounted) return;
    ref.invalidate(storedSpaceHoldsProvider);
    sync.requestSync();
    setState(() => _generation++);
  }

  void _picked(String? picked) {
    if (picked == _selected) return;
    if (picked == null || picked == _mine) {
      widget.onChanged(null, null);
      return;
    }
    final at = picked.indexOf(_at);
    if (at < 0) {
      widget.onChanged(picked, picked == widget.value ? widget.picked : null);
      return;
    }
    final space = picked.substring(0, at);
    final collection = picked.substring(at + 1);
    if (space == _original && widget.entryId != null) {
      if (widget.value == _original) {
        final label = _labels[picked] ?? space;
        unawaited(_move(space, collection, label));
        return;
      }
      // Back from another choice before saving: it stays where it is
      widget.onChanged(space, null);
      return;
    }
    widget.onChanged(space, (space: space, collection: collection));
  }
}
