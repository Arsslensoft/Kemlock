import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/features/export/bitwarden_json_export.dart';
import 'package:kemlock_core/features/export/csv_export.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../core/time.dart';
import '../../i18n/messages.dart';
import '../../platform/files.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import '../links/link_account.dart';
import '../spaces/hidden_passwords.dart';
import '../spaces/remembered_export_policies.dart';
import '../vault/owner_check.dart';
import 'space_export.dart';
import 'transfer_widgets.dart';

/// What a plain-text export for another app is.
enum PlainExportFormat {
  /// The logins and notes as a CSV in Bitwarden's columns, which nearly every password manager reads.
  csv,

  /// The codes as one otpauth:// link a line, which every authenticator reads.
  links,

  /// Everything Bitwarden has an item for, as its unencrypted JSON export.
  bitwarden,
}

/// Opens the sheet that writes a plain file for another app: a CSV of logins, a list of otpauth:// links or a Bitwarden JSON.
Future<void> showPlainExportSheet(BuildContext context) =>
    showAppBottomSheet<void>(context, label: context.t('export.plain.title'), builder: (_) => const PlainExportSheet());

/// The line on the export sheet that opens [PlainExportSheet].
class PlainExportRow extends StatelessWidget {
  const PlainExportRow({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.t('export.plain.row.title'), style: AppType.body2.copyWith(color: p.text)),
        const SizedBox(height: 4),
        Text(context.t('export.plain.row.detail'), style: AppType.caption.copyWith(color: p.textSecondary)),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          style: smallButtonStyle,
          onPressed: () => unawaited(showPlainExportSheet(context)),
          icon: const Icon(Icons.table_view_outlined, size: 18),
          label: Text(context.t('export.plain.row.button')),
        ),
      ],
    );
  }
}

/// `klavidor-logins-2026-12-07T09-00-00.csv`: the time the export was made, in UTC.
String plainExportFileName(DateTime now, PlainExportFormat format) {
  final stamp = isoString(now).replaceAll(RegExp('[:.]'), '-').substring(0, 19);
  return switch (format) {
    PlainExportFormat.csv => 'klavidor-logins-$stamp.csv',
    PlainExportFormat.links => 'klavidor-codes-$stamp.txt',
    PlainExportFormat.bitwarden => 'klavidor-bitwarden-$stamp.json',
  };
}

/// The plain-text files for another app, behind the warning of the plain export: every secret in them is in the clear, so nothing is
/// written before the person has said they understand it and shown it is them ([ownerCheckProvider]). Items of a space that forbids
/// export stay out, and so do logins whose password a space hides from this member, as in the other exports. What the file holds is
/// made from the vault as it is once the check has passed, is handed to the save dialog or share sheet and is kept nowhere.
class PlainExportSheet extends ConsumerStatefulWidget {
  const PlainExportSheet({super.key});

  @override
  ConsumerState<PlainExportSheet> createState() => _PlainExportSheetState();
}

class _PlainExportSheetState extends ConsumerState<PlainExportSheet> {
  PlainExportFormat _format = PlainExportFormat.csv;
  bool _understood = false;
  bool _busy = false;
  bool _done = false;
  String? _error;
  String? _savedPath;

  Future<void> _export() async {
    if (_busy || !_understood) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // Before any secret is read
      if (!await ref.read(ownerCheckProvider)(context, ref, context.t('export.confirm')) || !mounted) return;
      await ref.read(rememberedExportPoliciesProvider.notifier).ready;
      if (!mounted) return;
      final vault = ref.read(vaultControllerProvider);
      final exportable = ExportableVault.of(vault, ref.read(spaceExportRuleProvider));
      final logins = ref.read(hiddenPasswordsProvider).withoutHidden(exportable.logins);
      final now = ref.read(clockProvider)();
      final String text;
      switch (_format) {
        case PlainExportFormat.csv:
          text = exportLoginsCsv(logins, exportable.accounts, notes: exportable.notes, owner: ref.read(linkAccountProvider));
        case PlainExportFormat.links:
          text = exportCodeLinks(exportable.accounts).text;
        case PlainExportFormat.bitwarden:
          text = (await exportBitwardenJson(
            logins: logins,
            accounts: exportable.accounts,
            cards: exportable.cards,
            identities: exportable.identities,
            notes: exportable.notes,
            keys: exportable.keys,
            owner: ref.read(linkAccountProvider),
          )).text;
      }
      final result = await ref
          .read(fileServiceProvider)
          .saveFile(
            plainExportFileName(now, _format),
            utf8.encode(text),
            mimeType: switch (_format) {
              PlainExportFormat.csv => 'text/csv',
              PlainExportFormat.links => 'text/plain',
              PlainExportFormat.bitwarden => 'application/json',
            },
          );
      // Closed without saving: nothing was exported
      if (result is SaveCancelled || !mounted) return;
      setState(() {
        _done = true;
        _savedPath = result is Saved ? result.location : null;
      });
    } catch (_) {
      // Never the error's text: it could hold what was being written
      if (mounted) setState(() => _error = context.t('export.plain.error'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final vault = ref.watch(vaultControllerProvider);
    final exportable = ExportableVault.of(vault, ref.watch(spaceExportRuleProvider));
    final loginItems = ref.watch(hiddenPasswordsProvider).withoutHidden(exportable.logins);
    final logins = loginItems.length;
    // Websites a column of addresses can't hold ("never fill", patterns), which the CSV leaves out
    final leftOutRules = csvLeftOutRules(loginItems);
    final codes = exportable.accounts.length;
    final others = exportable.cards.length + exportable.identities.length + exportable.notes.length + exportable.keys.length;
    // Passkeys, files and other people's keys have no item in Bitwarden's file
    final noItem = exportable.passkeys.length + exportable.files.length + vault.contacts.length;
    final held = switch (_format) {
      PlainExportFormat.csv => logins + exportable.notes.length,
      PlainExportFormat.links => codes,
      PlainExportFormat.bitwarden => logins + others,
    };
    return TransferSheet(
      icon: Icons.table_view_outlined,
      title: context.t('export.plain.title'),
      actions: [
        SheetCloseButton(label: context.t(_done ? 'export.close' : 'export.cancel')),
        if (!_done)
          FilledButton.icon(
            onPressed: _busy || !_understood || held == 0 ? null : _export,
            icon: const Icon(Icons.file_download_outlined, size: 20),
            label: Text(context.t('export.plaintext.button')),
          ),
      ],
      children: spaced([
        Text(context.t('export.plain.body'), style: AppType.body1.copyWith(color: p.textSecondary)),
        SegmentedControl<PlainExportFormat>(
          semanticLabel: context.t('export.plain.title'),
          value: _format,
          scrollable: true,
          onChanged: (format) => setState(() => _format = format),
          options: [
            SegmentOption(value: PlainExportFormat.csv, label: context.t('export.plain.csv')),
            SegmentOption(value: PlainExportFormat.links, label: context.t('export.plain.links')),
            SegmentOption(value: PlainExportFormat.bitwarden, label: context.t('export.plain.bitwarden')),
          ],
        ),
        Text(context.t('export.plain.detail.${_format.name}'), style: AppType.caption.copyWith(color: p.textSecondary)),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (_format != PlainExportFormat.links && logins > 0) TransferTag(context.t('export.chip.logins', {'count': logins})),
            if (_format != PlainExportFormat.csv && codes > 0) TransferTag(context.t('export.chip.accounts', {'count': codes})),
            if (_format != PlainExportFormat.links && exportable.notes.isNotEmpty)
              TransferTag(context.t('export.chip.notes', {'count': exportable.notes.length})),
            if (_format == PlainExportFormat.bitwarden && exportable.cards.isNotEmpty)
              TransferTag(context.t('export.chip.cards', {'count': exportable.cards.length})),
            if (_format == PlainExportFormat.bitwarden && exportable.identities.isNotEmpty)
              TransferTag(context.t('export.chip.identities', {'count': exportable.identities.length})),
            if (_format == PlainExportFormat.bitwarden && exportable.keys.isNotEmpty)
              TransferTag(context.t('export.chip.keys', {'count': exportable.keys.length})),
          ],
        ),
        if (held == 0) AppAlert(severity: AlertSeverity.info, child: Text(context.t('export.plain.nothing'))),
        if (_format == PlainExportFormat.csv && codes > 0)
          Text(context.t('export.plain.csv.codes'), style: AppType.caption.copyWith(color: p.textSecondary)),
        if (_format == PlainExportFormat.csv && leftOutRules > 0)
          AppAlert(
            key: const ValueKey('csv-left-out-rules'),
            severity: AlertSeverity.info,
            child: Text(context.t('export.plain.csv.rules', {'count': leftOutRules})),
          ),
        if (_format == PlainExportFormat.bitwarden && noItem > 0)
          Text(context.t('export.plain.bitwarden.left', {'count': noItem}), style: AppType.caption.copyWith(color: p.textSecondary)),
        for (final MapEntry(:key, :value) in exportable.blocked.entries)
          AppAlert(severity: AlertSeverity.info, child: Text(context.t('export.cxf.space', {'count': value, 'name': key}))),
        if (_error != null) AppAlert(severity: AlertSeverity.error, child: Text(_error!)),
        if (_done)
          AppAlert(
            severity: AlertSeverity.success,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(context.t('export.plain.done')),
                if (_savedPath != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Opacity(opacity: 0.85, child: Text(_savedPath!, style: AppType.caption)),
                  ),
              ],
            ),
          )
        else ...[
          AppAlert(
            severity: AlertSeverity.warning,
            icon: const Icon(Icons.lock_open_rounded, size: 20),
            child: Text(context.t('export.plain.warning')),
          ),
          Group(
            children: [
              GroupRow(
                first: true,
                icon: const Icon(Icons.check_circle_outline_rounded),
                primary: context.t('export.plain.understood'),
                control: Semantics(
                  label: context.t('export.plain.understood'),
                  child: AppSwitch(value: _understood, onChanged: _busy ? null : (on) => setState(() => _understood = on)),
                ),
              ),
            ],
          ),
        ],
      ]),
    );
  }
}
