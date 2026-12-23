// A space whose server was restored from an older backup (`ChainProblem.rolledBack`): what the server's shorter chain
// changes, read before it is accepted. Nothing of the space moves until then, and accepting it asks for a fingerprint
// to be compared again (`KmSpaceSync.acceptRestoredChain`).

library;

import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';
import '../sync/sync_sheet_frame.dart';
import 'space_chain.dart' show SignedChainEntry;
import 'space_contact.dart' show ContactKind, FirstContact, compareWith;
import 'space_overview.dart' show memberStatus, shortId;
import 'space_restore.dart' show SpaceRestorePreview;
import 'space_state.dart';

/// What [account] compares after a restore, where first contact gave [first]. A comparison is made even where first contact
/// would skip it: with an Owner, or else another confirmed member, or, alone in the space, of the person's own fingerprint
/// as the space records it. [chain] is the verified chain [state] comes from.
FirstContact restoredContact(FirstContact first, SpaceState state, List<SignedChainEntry> chain, String account) {
  if (first.kind != ContactKind.creator && first.kind != ContactKind.vouched) {
    return first;
  }
  final others = [
    for (final member in state.confirmedMembers)
      if (member.id != account) member,
  ];
  if (others.isEmpty) {
    return compareWith(state: state, chain: chain, person: account, admittedAt: 0);
  }
  final owners = [
    for (final member in others)
      if (member.role == SpaceRole.owner) member,
  ];
  return FirstContact(
    kind: ContactKind.pickOwner,
    admittedAt: 0,
    candidates: [for (final member in owners.isEmpty ? others : owners) member.id],
  );
}

/// The button that accepts the server's chain, for tests.
const acceptRestoredKey = ValueKey('space-restored-accept');

/// The person's word that the whole member list is right, asked when the review is incomplete, for tests.
const restoredMembersKey = ValueKey('space-restored-members');

class RestoredSpaceView extends StatefulWidget {
  const RestoredSpaceView({
    super.key,
    required this.preview,
    required this.account,
    required this.names,
    required this.onAccept,
    this.changed = false,
  });

  final SpaceRestorePreview preview;

  /// The account whose app this is: only a confirmed member of the server's copy is offered to accept it.
  final String account;

  /// The members' names by account id; one left out shows as the start of its id.
  final Map<String, String> names;

  /// Accepts the chain [preview] was made of.
  final Future<void> Function() onAccept;

  /// The server's chain changed while the last one was being read, which is why this is shown again.
  final bool changed;

  @override
  State<RestoredSpaceView> createState() => _RestoredSpaceViewState();
}

class _RestoredSpaceViewState extends State<RestoredSpaceView> {
  var _busy = false;
  var _failed = false;

  /// Whether the person said the whole member list of this preview is right.
  var _checked = false;

  @override
  void didUpdateWidget(RestoredSpaceView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Another copy of the chain has another list to check
    if (!identical(oldWidget.preview, widget.preview)) _checked = false;
  }

  Future<void> _accept() async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.onAccept();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
    if (mounted) setState(() => _busy = false);
  }

  String _names(Set<String> ids) => [for (final id in ids) widget.names[id] ?? shortId(id)].join(', ');

  @override
  Widget build(BuildContext context) {
    final preview = widget.preview;
    final member = preview.state.member(widget.account)?.isConfirmed ?? false;
    return SyncSheetFrame(
      icon: const Icon(Icons.restore_rounded),
      title: context.t('space.restored.title'),
      actions: [
        if (member)
          FilledButton(
            key: acceptRestoredKey,
            // A review that can't name every change asks for the whole list first: nothing is written before that
            onPressed: _busy || !(preview.complete || _checked) ? null : _accept,
            child: Text(context.t('space.restored.accept')),
          ),
      ],
      children: [
        if (widget.changed) AppAlert(severity: AlertSeverity.warning, child: Text(context.t('space.restored.changed'))),
        SheetText(context.t('space.restored.body')),
        if (!member) AppAlert(severity: AlertSeverity.error, child: Text(context.t('space.restored.notMember'))),
        if (!preview.complete) AppAlert(severity: AlertSeverity.warning, child: Text(context.t('space.restored.incomplete'))),
        if (preview.returning.isNotEmpty)
          AppAlert(severity: AlertSeverity.error, child: Text(context.t('space.restored.returning', {'names': _names(preview.returning)}))),
        if (preview.widened.isNotEmpty)
          AppAlert(severity: AlertSeverity.warning, child: Text(context.t('space.restored.widened', {'names': _names(preview.widened)}))),
        if (preview.missing.isNotEmpty) SheetText(context.t('space.restored.missing', {'names': _names(preview.missing)})),
        if (preview.keysRolledBack) AppAlert(severity: AlertSeverity.warning, child: Text(context.t('space.restored.keys'))),
        if (member && !preview.complete) ...[
          Text(context.t('space.members.title'), style: AppType.h6),
          for (final listed in preview.state.members.values)
            if (listed.inSpace)
              SheetText(
                '${widget.names[listed.id] ?? shortId(listed.id)} · ${context.t('space.pending.role', {'role': listed.role.wire})}'
                ' · ${context.t('space.member.status', {'status': memberStatus(listed, accepted: false)})}',
              ),
          CheckboxListTile(
            key: restoredMembersKey,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _checked,
            onChanged: _busy ? null : (checked) => setState(() => _checked = checked ?? false),
            title: Text(context.t('space.restored.checked')),
          ),
        ],
        if (_busy) const LinearProgressIndicator(),
        if (_failed) AppAlert(severity: AlertSeverity.error, child: Text(context.t('space.restored.failed'))),
      ],
    );
  }
}
