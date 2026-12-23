import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/features/import/formats/keepass/keepass_import.dart';
import 'package:kemlock_core/models/item_link.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../core/public_suffixes.dart';
import '../../core/toasts.dart';
import '../../crypto/bytes.dart';
import '../../i18n/messages.dart';
import '../../models/login.dart';
import '../../models/secure_note.dart';
import '../../models/vault_file.dart';
import '../../platform/files.dart';
import '../../ui/ui.dart';
import '../../vault/attachment_store.dart';
import '../../vault/export_archive.dart' show archiveTotalLimit;
import '../../vault/vault_controller.dart';
import '../duplicates/duplicate_normalise.dart' show SiteResolver;
import '../duplicates/duplicate_sites.dart';
import '../export/transfer_widgets.dart';
import 'formats/import_extras.dart';
import 'import_merge.dart';

/// Imports a KeePass database (KDBX 3.1 and 4.x, with its password and key file) or KeePass's unencrypted XML export: its logins,
/// their one-time codes, notes and attachments (as File items). With a [file], the sheet opens on it as already chosen. The key
/// derivation runs in a background isolate, off the UI thread.
Future<void> showKeePassImportSheet(BuildContext context, {PickedFile? file}) => showAppBottomSheet<void>(
  context,
  label: context.t('import.keepass.title'),
  // A drag would close it without asking, in the middle of an import too
  enableDrag: false,
  builder: (_) => KeePassImportSheet(file: file),
);

/// What each reason a KeePass item was left out says.
const _skipIds = {
  SkipReason.file: 'import.keepass.skip.file',
  SkipReason.unreadable: 'import.keepass.skip.unreadable',
  SkipReason.totpSecret: 'import.keepass.skip.totpSecret',
};

/// The most skipped items the preview lists by name; the rest are counted.
const _skipsListed = 50;

class KeePassImportSheet extends ConsumerStatefulWidget {
  const KeePassImportSheet({super.key, this.file});

  final PickedFile? file;

  @override
  ConsumerState<KeePassImportSheet> createState() => _KeePassImportSheetState();
}

class _KeePassImportSheetState extends ConsumerState<KeePassImportSheet> {
  final _password = TextEditingController();
  final _reviewKey = GlobalKey();
  PickedFile? _file;
  PickedFile? _keyFile;
  KeePassFormat? _format;
  bool _attachments = true;
  bool _emptyPassword = false;
  bool _loading = false;
  String? _error;
  KeePassImport? _result;
  ImportPreview? _preview;

  /// The import is being saved: the sheet stays open until it is.
  bool _importing = false;

  @override
  void initState() {
    super.initState();
    final file = widget.file;
    if (file != null) _choose(file);
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _choose(PickedFile file) {
    _password.clear();
    _emptyPassword = false;
    _file = file;
    _format = detectKeePass(file.bytes);
    _error = null;
    _result = null;
    _preview = null;
  }

  /// Picks a file, refusing one too large to read.
  Future<PickedFile?> _pick() async {
    final toasts = ref.read(toastsProvider.notifier);
    final tooLarge = context.t('files.tooLarge');
    final picked = await ref.read(fileServiceProvider).pickFile(maxBytes: archiveTotalLimit);
    if (picked == null || picked.bytes.length <= archiveTotalLimit) return picked;
    toasts.show(tooLarge, severity: ToastSeverity.error);
    return null;
  }

  Future<void> _browse() async {
    final picked = await _pick();
    if (picked == null || !mounted) return;
    setState(() => _choose(picked));
  }

  Future<void> _browseKeyFile() async {
    final picked = await _pick();
    if (picked == null || !mounted) return;
    setState(() {
      _keyFile = picked;
      _error = null;
    });
  }

  String _message(Object error) {
    if (error is KdbxException) {
      return context.t('import.keepass.error.${error.problem.name}', {'detail': error.detail == null ? '' : ' (${error.detail})'});
    }
    return context.t('import.keepass.error.corrupt');
  }

  bool get _needsPassword => _format == KeePassFormat.kdbx;

  bool get _canOpen =>
      _file != null && _format != null && !_loading && (!_needsPassword || _password.text.isNotEmpty || _keyFile != null || _emptyPassword);

  Future<void> _open() async {
    final file = _file;
    if (file == null || !_canOpen) return;
    setState(() {
      _error = null;
      _loading = true;
    });
    try {
      final now = ref.read(clockProvider)().millisecondsSinceEpoch;
      final result = await readKeePass(
        file.bytes,
        password: _password.text.isEmpty ? null : _password.text,
        keyFile: _keyFile?.bytes,
        now: now,
        attachments: _attachments,
        emptyPassword: _emptyPassword && _password.text.isEmpty,
      );
      if (!mounted) return;
      // The database is open: the password is not kept in the field any longer
      _password.clear();
      setState(() {
        _result = result;
        _preview = ImportPreview(
          accounts: result.accounts,
          backupServices: const [],
          logins: result.logins,
          notes: result.notes,
          files: result.files,
          skips: [for (final skip in result.skips) ImportSkip(skip.title, SkipReason.values.byName(skip.reason.name), detail: skip.detail)],
        );
      });
      revealAfterFrame(_reviewKey);
    } on Object catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _import() async {
    final preview = _preview;
    final result = _result;
    if (preview == null || result == null || _importing) return;
    final before = ref.read(vaultControllerProvider);
    final sites = siteResolver(suffixes: ref.read(publicSuffixListProvider).value);
    final controller = ref.read(vaultControllerProvider.notifier);
    final store = ref.read(attachmentStoreProvider);
    final navigator = Navigator.of(context);
    setState(() => _importing = true);
    try {
      // The files first, so an item never names a file the store could have had; one that can't be stored is left out
      final stored = <VaultFile>[];
      for (final file in _incoming(preview, before, sites).files) {
        try {
          await store.write(before.vault.id, file.file.id, result.fileBytes[file.file.id]!, unb64(file.file.key));
          stored.add(file);
        } on Object {
          // No room, or the store failed: the item comes in without its file
        }
      }
      // Worked out from the vault as it is now, and saved with no wait in between: it may have changed, locked, or be another one
      final vault = mounted ? ref.read(vaultControllerProvider) : null;
      if (vault == null || !vault.isUnlocked || !identical(vault.session, before.session) || vault.vault.id != before.vault.id) {
        controller.importStopped();
      } else {
        final (:logins, :notes, files: _) = _incoming(preview, vault, sites);
        // Only the codes of the logins that come in: a login the vault held already brings neither
        final codes = {for (final login in logins) ?login.accountId};
        final merged = mergeImport(
          ImportPreview(
            accounts: [
              for (final account in preview.accounts)
                if (codes.contains(account.id)) account,
            ],
            backupServices: const [],
          ),
          accounts: vault.allAccounts,
          services: vault.allBackupServices,
          mode: ImportMode.merge,
          keepServices: true,
        );
        // A login whose code the merge folded into another names that one, as does any link to it
        final ids = merged.accountIds;
        final owners = {for (final login in logins) login.id, for (final note in notes) note.id};
        final files = [
          for (final file in stored)
            if (file.links.any((link) => owners.contains(link.key))) file,
        ];
        final held = {for (final file in files) file.id};
        List<ItemLink> keep(List<ItemLink> links) => [
          for (final link in links)
            if (!result.files.any((file) => file.id == link.key) || held.contains(link.key)) link,
        ];
        await controller.imported(
          merged.accounts,
          merged.backupServices,
          logins: [for (final login in movedLogins(logins, ids)) login.copyWith(links: keep(login.links))],
          notes: [for (final note in movedLinks(notes, ids)) note.copyWith(links: keep(note.links))],
          files: movedLinks(files, ids),
        );
      }
      if (mounted) navigator.pop();
    } catch (_) {
      controller.importFailed();
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  /// The logins and notes of [preview] that [vault] doesn't hold, and the files of those that come in.
  ({List<Login> logins, List<SecureNote> notes, List<VaultFile> files}) _incoming(
    ImportPreview preview,
    VaultState vault,
    SiteResolver sites,
  ) {
    final logins = newLogins(preview, vault.allLogins, accounts: vault.accounts, mode: ImportMode.merge, sites: sites);
    final notes = newNotes(preview, vault.allNotes);
    final owners = {for (final login in logins) login.id, for (final note in notes) note.id};
    return (
      logins: logins,
      notes: notes,
      files: [
        for (final file in newFiles(preview, vault.allFiles))
          if (file.links.any((link) => owners.contains(link.key))) file,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final vault = ref.watch(vaultControllerProvider);
    final sites = siteResolver(suffixes: ref.watch(publicSuffixListProvider).value);
    final preview = _preview;
    final result = _result;
    final added = preview == null
        ? 0
        : newLogins(preview, vault.allLogins, accounts: vault.accounts, mode: ImportMode.merge, sites: sites).length +
              newNotes(preview, vault.allNotes).length;
    final total = preview == null ? 0 : preview.logins.length + preview.notes.length;
    final error = _error ?? (_file != null && _format == null ? context.t('import.keepass.error.unsupported') : null);

    final sheet = TransferSheet(
      icon: Icons.lock_open_outlined,
      title: context.t('import.keepass.title'),
      actions: [
        SheetCloseButton(label: context.t('import.cancel')),
        FilledButton.icon(
          onPressed: preview != null && added > 0 && !_importing ? _import : null,
          icon: const Icon(Icons.file_upload_outlined, size: 20),
          label: Text(context.t('import.button.items')),
        ),
      ],
      children: [
        Text(context.t('import.keepass.body'), style: AppType.body1.copyWith(color: p.textSecondary)),
        const SizedBox(height: 16),
        if (error != null) ...[AppAlert(severity: AlertSeverity.error, child: Text(error)), const SizedBox(height: 16)],

        // Step 1 – the database
        StepOverline(context.t('import.keepass.step1')),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              style: smallButtonStyle,
              onPressed: _loading ? null : _browse,
              icon: const Icon(Icons.file_upload_outlined, size: 18),
              label: Text(context.t('import.browse')),
            ),
            if (_file != null)
              TransferTag(
                _file!.name,
                onDelete: _loading
                    ? null
                    : () => setState(() {
                        _file = null;
                        _format = null;
                        _result = null;
                        _preview = null;
                        _error = null;
                        _emptyPassword = false;
                        _password.clear();
                      }),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Divider(height: 1, color: p.divider),
        const SizedBox(height: 16),

        // Step 2 – the password and the key file
        StepOverline(context.t('import.keepass.step2')),
        if (_format == KeePassFormat.xml) ...[
          const SizedBox(height: 8),
          AppAlert(severity: AlertSeverity.info, child: Text(context.t('import.plaintext.detected'))),
        ],
        if (_format == KeePassFormat.kdbx) ...[
          const SizedBox(height: 8),
          PasswordField(
            controller: _password,
            label: context.t('import.keepass.field.password'),
            dense: true,
            enabled: !_loading,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => unawaited(_open()),
          ),
          const SizedBox(height: 8),
          Group(
            children: [
              GroupRow(
                first: true,
                icon: const Icon(Icons.password_rounded),
                primary: context.t('import.keepass.emptyPassword'),
                secondary: context.t('import.keepass.emptyPassword.detail'),
                control: Semantics(
                  label: context.t('import.keepass.emptyPassword'),
                  child: AppSwitch(value: _emptyPassword, onChanged: _loading ? null : (on) => setState(() => _emptyPassword = on)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                style: smallButtonStyle,
                onPressed: _loading ? null : _browseKeyFile,
                icon: const Icon(Icons.vpn_key_outlined, size: 18),
                label: Text(context.t('import.keepass.keyFile.choose')),
              ),
              if (_keyFile != null) TransferTag(_keyFile!.name, onDelete: _loading ? null : () => setState(() => _keyFile = null)),
            ],
          ),
          const SizedBox(height: 6),
          Text(context.t('import.keepass.keyFile.hint'), style: AppType.caption.copyWith(color: p.textSecondary)),
        ],
        if (_format != null) ...[
          const SizedBox(height: 8),
          Group(
            children: [
              GroupRow(
                first: true,
                icon: const Icon(Icons.attach_file_rounded),
                primary: context.t('import.keepass.attachments'),
                secondary: context.t('import.keepass.attachments.detail'),
                control: Semantics(
                  label: context.t('import.keepass.attachments'),
                  child: AppSwitch(value: _attachments, onChanged: _loading ? null : (on) => setState(() => _attachments = on)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              onPressed: _canOpen ? _open : null,
              icon: const Icon(Icons.key_rounded, size: 20),
              label: Text(context.t('import.keepass.open')),
            ),
          ),
        ],
        if (_file == null) ...[
          const SizedBox(height: 4),
          Text(context.t('import.step2.hint'), style: AppType.caption.copyWith(color: p.textDisabled)),
        ],
        if (_loading) ...[const SizedBox(height: 10), WorkingNote(caption: context.t('import.keepass.loading'))],

        // Step 3 – review
        if (preview != null && result != null) ...[
          const SizedBox(height: 16),
          Divider(height: 1, color: p.divider),
          const SizedBox(height: 16),
          StepOverline(context.t('import.keepass.step3')),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (preview.logins.isNotEmpty) TransferTag(context.t('export.chip.logins', {'count': preview.logins.length})),
              if (preview.accounts.isNotEmpty) TransferTag(context.t('export.chip.accounts', {'count': preview.accounts.length})),
              if (preview.notes.isNotEmpty) TransferTag(context.t('export.chip.notes', {'count': preview.notes.length})),
              if (preview.files.isNotEmpty) TransferTag(context.t('export.chip.files', {'count': preview.files.length})),
            ],
          ),
          const SizedBox(height: 8),
          AppAlert(
            severity: AlertSeverity.info,
            child: Text(context.t('import.keepass.info', {'newCount': added, 'dupCount': total - added})),
          ),
          if (result.recycled > 0) ...[
            const SizedBox(height: 8),
            AppAlert(severity: AlertSeverity.info, child: Text(context.t('import.keepass.recycled', {'count': result.recycled}))),
          ],
          if (result.expiring > 0) ...[
            const SizedBox(height: 8),
            AppAlert(severity: AlertSeverity.info, child: Text(context.t('import.keepass.expiry', {'count': result.expiring}))),
          ],
          if (preview.skips.isNotEmpty) ...[
            const SizedBox(height: 8),
            AppAlert(
              severity: AlertSeverity.warning,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(context.t('import.cxf.skipped', {'count': preview.skips.length})),
                  for (final skip in preview.skips.take(_skipsListed))
                    Text(
                      '${skip.title.isEmpty ? '—' : skip.title}: ${context.t(_skipIds[skip.reason]!)}'
                      '${skip.detail == null ? '' : ' (${skip.detail})'}',
                    ),
                  if (preview.skips.length > _skipsListed)
                    Text(context.t('import.cxf.skippedMore', {'count': preview.skips.length - _skipsListed})),
                ],
              ),
            ),
          ],
          // The end of the review, which the sheet scrolls to once the database is open.
          SizedBox(key: _reviewKey, height: 1),
          if (_importing) ...[const SizedBox(height: 10), const WorkingNote()],
        ],
      ],
    );
    // Back and a tap outside wait for the import to be saved
    return PopScope(canPop: !_importing, child: sheet);
  }
}
