// What a held item with no accepted copy holds (`KmSpaceSync.heldContent`), for the person to see before they keep it: who
// wrote it and its fields, secrets masked. Nothing here copies a value.

import 'dart:async';

import 'package:kemlock_core/models/item_history.dart';
import 'package:kemlock_core/vault/item_links.dart' show entriesOf;
import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';
import '../history/item_history_section.dart' show fieldLabel;
import '../lock/gate_widgets.dart';
import '../sync/kemlock/km_kinds.dart' show kmDocOf;
import 'server_spaces.dart' show HeldSpaceContent;

/// What names an item of a kind that keeps no history; nothing of its secrets is among them.
const _facts = ['issuer', 'label', 'name', 'title', 'rpId', 'userName', 'username'];

/// One line of an item: its field (null for one shown without a label), its value and whether it is a secret.
typedef _Line = ({String? key, String text, bool secret});

({List<_Line> lines, bool partial}) _read(HeldSpaceContent content) {
  try {
    final entry = entriesOf(kmDocOf([(kind: content.kind, json: content.entry)])).first;
    if (historyKindOf(entry) != null) {
      // Against a version that held nothing, every field the item has reads as added
      return (
        lines: [
          for (final change in changesSince(entry, const ItemVersion(at: 0, data: {})))
            if (change.after case final after? when after.isNotEmpty) (key: change.key, text: after, secret: change.secret),
        ],
        partial: content.entry.containsKey('attachments'),
      );
    }
  } catch (_) {
    // An entry this version can't read shows what names it
  }
  return (
    lines: [
      for (final fact in _facts)
        if (content.entry[fact] case final String text when text.isNotEmpty) (key: null, text: text, secret: false),
    ],
    partial: true,
  );
}

class HeldContentView extends StatefulWidget {
  const HeldContentView({super.key, required this.content, required this.writer, required this.hidden, required this.mayReveal});

  final HeldSpaceContent content;

  /// The name of the member whose signature on the copy checks out, or null when none does.
  final String? writer;

  /// Whether the person's grant keeps the item's secrets from them: none is shown then.
  final bool hidden;

  /// Asked before a secret is shown; without it none is.
  final Future<bool> Function()? mayReveal;

  @override
  State<HeldContentView> createState() => _HeldContentViewState();
}

class _HeldContentViewState extends State<HeldContentView> {
  final _shown = <String>{};

  Future<void> _toggle(String key) async {
    if (_shown.remove(key)) {
      setState(() {});
      return;
    }
    final may = widget.mayReveal;
    if (widget.hidden || may == null || !await may() || !mounted) return;
    setState(() => _shown.add(key));
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final (:lines, :partial) = _read(widget.content);
    final writer = widget.writer;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(writer == null ? context.t('space.held.writerUnknown') : context.t('space.held.writtenBy', {'name': writer})),
        for (final line in lines)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (line.key case final key?) Text(fieldLabel(context, key), style: AppType.caption.copyWith(color: p.textSecondary)),
                      Text(
                        line.secret && !_shown.contains(line.key) ? '••••••••••' : line.text,
                        style: (line.secret ? AppType.mono() : AppType.body2).copyWith(color: p.text),
                      ),
                    ],
                  ),
                ),
                if (line.key case final key? when line.secret && !widget.hidden && widget.mayReveal != null)
                  RevealPasswordButton(
                    name: fieldLabel(context, key),
                    shown: _shown.contains(key),
                    onPressed: () => unawaited(_toggle(key)),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 8),
        if (partial) Text(context.t('space.held.partial')),
        Text(context.t('space.held.notChecked')),
      ],
    );
  }
}
