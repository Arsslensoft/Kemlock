/// The Secret Key of a Kemlock Server account on this phone, and the Emergency Sheet that keeps a copy of it.
///
/// An account with a Secret Key (2SKD) needs it with the master password to sign in on a new device, and for the changes that
/// prove the password again (a new password, a new address, erasing the account). The server never has it. This phone keeps
/// it sealed in the open vault (`kemlock_secret_keys.dart`). Here the person:
///
/// - types it, or scans the QR of the Emergency Sheet, when this phone doesn't hold it (a phone that signed in through a
///   passkey or SSO, or after "Turn off");
/// - sees it on the Emergency Sheet, with its QR, and copies it (the sensitive clipboard), saves it, prints it, or removes it
///   from this phone.
///
/// Saving or sharing the sheet writes the key in clear where the person puts it: that is what the sheet is for, and the
/// sheet says so.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../core/providers.dart';
import '../../../core/toasts.dart';
import '../../../i18n/messages.dart';
import '../../../platform/files.dart';
import '../../../platform/printer.dart';
import '../../../platform/secret_clipboard.dart';
import '../../../ui/ui.dart';
import '../../export/qr_printout.dart' show QrPdfFonts;
import '../../settings/auto_lock.dart';
import '../../vault/owner_check.dart';
import '../kemlock/km_account_changes.dart';
import '../kemlock/km_secret_key_entry.dart';
import '../sync_sheet_frame.dart';
import 'account_secret_key_step.dart';
import 'account_support.dart';
import 'emergency_sheet_pdf.dart';

class KemlockSecretKeySheet extends ConsumerStatefulWidget {
  const KemlockSecretKeySheet({super.key, required this.profile});

  final KmProfile profile;

  @override
  ConsumerState<KemlockSecretKeySheet> createState() => _KemlockSecretKeySheetState();
}

class _KemlockSecretKeySheetState extends ConsumerState<KemlockSecretKeySheet> {
  final _typed = TextEditingController();
  KmHeldSecretKey? _held;
  var _loaded = false;
  var _shown = false;
  var _scanning = false;
  var _busy = false;
  Object? _error;
  String? _notice;
  var _confirmRemove = false;

  KmProfile get _profile => widget.profile;

  @override
  void initState() {
    super.initState();
    _typed.addListener(() => setState(() {}));
    unawaited(_load());
  }

  @override
  void dispose() {
    _typed.dispose();
    _held?.v1?.wipeKey();
    _held?.v2?.wipeKey();
    super.dispose();
  }

  Uri? get _server {
    final target = kemlockTargetOf(ref);
    return target == null ? null : Uri.tryParse(target.home.url);
  }

  Future<void> _load() async {
    final store = kemlockSecretKeysOf(ref);
    final server = _server;
    if (store != null && server != null) {
      try {
        final held = await store.held(server, _profile.userId);
        if (mounted) {
          setState(() => _held = held);
        } else {
          held.v1?.wipeKey();
          held.v2?.wipeKey();
        }
      } catch (_) {
        // Unreadable: treated as not held, and the person can enter it again
      }
    }
    if (mounted) setState(() => _loaded = true);
  }

  /// The key this phone holds for the account's version, as text, or null.
  String? get _text {
    final held = _held;
    if (held == null) return null;
    return switch (_profile.secretKeyVersion) {
      1 => held.v1?.format(),
      2 => held.v2?.format(),
      _ => held.v1?.format() ?? held.v2?.format(),
    };
  }

  Future<void> _guard(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _store() => _guard(() async {
    final store = kemlockSecretKeysOf(ref);
    final server = _server;
    if (store == null || server == null) throw StateError('no vault');
    final entry = parseKmSecretKeyEntry(_typed.text, expectedVersion: _profile.secretKeyVersion);
    try {
      // A scanned sheet names its server and address: another account's key would be kept for this one, and every password
      // change would then fail on it
      if (!entry.namesAccount(server, _profile.email)) throw const KmSecretKeyEntryError(KmSecretKeyEntryProblem.mismatch);
      if (entry.v1 case final key?) await store.saveSecretKey(server, _profile.userId, key);
      if (entry.v2 case final key?) await store.saveSecretKeyV2(server, _profile.userId, key);
    } finally {
      entry.wipeKey();
    }
    _typed.clear();
    setState(() => _scanning = false);
    await _load();
    if (mounted) setState(() => _notice = context.t('kemlock.acct.secretKey.stored'));
  });

  void _scanned(String data) {
    setState(() {
      _scanning = false;
      _typed.text = data;
    });
    unawaited(_store());
  }

  Future<void> _remove() => _guard(() async {
    final store = kemlockSecretKeysOf(ref);
    final server = _server;
    if (store == null || server == null) return;
    await store.deleteSecretKey(server, _profile.userId);
    await store.deleteSecretKeyV2(server, _profile.userId);
    _held?.v1?.wipeKey();
    _held?.v2?.wipeKey();
    setState(() {
      _held = null;
      _shown = false;
      _confirmRemove = false;
    });
    if (mounted) setState(() => _notice = context.t('kemlock.acct.secretKey.removed'));
  });

  Future<void> _toggleShown() async {
    if (_shown) {
      setState(() => _shown = false);
      return;
    }
    if (!await ref.read(ownerCheckProvider)(context, ref, context.t('kemlock.acct.secretKey.show.confirm')) || !context.mounted) return;
    setState(() => _shown = true);
  }

  Future<void> _copy() async {
    if (_text == null) return;
    if (!await ref.read(ownerCheckProvider)(context, ref, context.t('kemlock.acct.secretKey.copy.confirm')) || !context.mounted) return;
    final text = _text;
    if (text == null) return;
    final copied = await ref.read(secretClipboardProvider).copy(text);
    if (!context.mounted) return;
    ref
        .read(toastsProvider.notifier)
        .show(
          context.t(copied ? 'kemlock.acct.secretKey.copied' : 'kemlock.acct.secretKey.copyFailed'),
          severity: copied ? ToastSeverity.success : ToastSeverity.error,
        );
  }

  KmEmergencySheetText? _sheet() {
    final text = _text;
    final server = _server;
    if (text == null || server == null) return null;
    return KmEmergencySheetText(
      serverUrl: server.toString(),
      email: _profile.email,
      formattedSecretKey: text,
      createdAt: ref.read(clockProvider)(),
    );
  }

  Future<void> _save() async {
    if (_sheet() == null) return;
    if (!await ref.read(ownerCheckProvider)(context, ref, context.t('kemlock.acct.secretKey.save.confirm')) || !context.mounted) return;
    await _guard(() async {
      final sheet = _sheet();
      if (sheet == null) return;
      final bytes = Uint8List.fromList(utf8.encode(sheet.toPrintableText()));
      final result = await ref.read(fileServiceProvider).saveFile('kemlock-emergency-sheet.txt', bytes, mimeType: 'text/plain');
      if (context.mounted && result is! SaveCancelled) setState(() => _notice = context.t('kemlock.acct.secretKey.saved'));
    });
  }

  EmergencySheetPage _page(KmEmergencySheetText sheet) => EmergencySheetPage(
    title: context.t('kemlock.acct.secretKey.sheet.title'),
    keep: context.t('kemlock.acct.secretKey.sheet.keep'),
    never: context.t('kemlock.acct.secretKey.sheet.never'),
    rows: [
      (label: context.t('kemlock.acct.secretKey.sheet.server'), value: sheet.serverUrl),
      (label: context.t('kemlock.acct.secretKey.sheet.account'), value: sheet.email),
      (label: context.t('kemlock.acct.secretKey.sheet.created'), value: sheet.createdAt.toUtc().toIso8601String().split('T').first),
      (label: context.t('kemlock.acct.secretKey.sheet.key'), value: sheet.formattedSecretKey),
    ],
    qr: sheet.toQrUri().toString(),
    scanHint: context.t('kemlock.acct.secretKey.sheet.scan'),
    passwordLabel: context.t('kemlock.acct.secretKey.sheet.password'),
  );

  Future<void> _print() async {
    if (_sheet() == null) return;
    if (!await ref.read(ownerCheckProvider)(context, ref, context.t('kemlock.acct.secretKey.print.confirm')) || !context.mounted) return;
    await _guard(() async {
      final sheet = _sheet();
      if (sheet == null) return;
      final page = _page(sheet);
      final printer = ref.read(printerProvider);
      final files = ref.read(fileServiceProvider);
      final holds = ref.read(autoLockHoldsProvider);
      final fonts = await QrPdfFonts.load();
      Future<Uint8List> layout(PdfPageFormat format) => buildEmergencySheetPdf(page, format, fonts);
      if (await printer.canPrint()) {
        // The print dialog hides the app; it mustn't lock behind it
        await holds.withHeld(() => printer.printPdf(name: 'Kemlock Emergency Sheet', layout: layout));
      } else {
        await files.shareFile('kemlock-emergency-sheet.pdf', await layout(PdfPageFormat.a4), mimeType: 'application/pdf');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final text = _text;
    final sheet = _sheet();
    final alert = _error != null
        ? AppAlert(severity: AlertSeverity.error, child: Text(accountProblemText(context, _error!)))
        : _notice != null
        ? AppAlert(severity: AlertSeverity.success, child: Text(_notice!))
        : null;
    return PopScope(
      canPop: !_busy,
      child: SyncSheetFrame(
        icon: const Icon(Icons.vpn_key_outlined),
        title: context.t('kemlock.acct.secretKey.title'),
        actions: [accountClose(context, busy: _busy)],
        children: [
          if (!_profile.hasSecretKey)
            SheetText(context.t('kemlock.acct.secretKey.none'))
          else ...[
            SheetText(context.t('kemlock.acct.secretKey.body', {'version': _profile.secretKeyVersion})),
            ?alert,
            if (!_loaded) const LinearProgressIndicator(),
            if (_loaded && text == null) ..._entry(context),
            if (text != null && sheet != null) ...[
              AppAlert(severity: AlertSeverity.warning, child: Text(context.t('kemlock.acct.secretKey.keepSafe'))),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: p.paper,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: p.divider),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _shown ? text : '•' * 24,
                        key: const ValueKey('secret-key-text'),
                        style: AppType.mono(fontSize: 15, color: p.text),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('secret-key-toggle'),
                      tooltip: context.t(_shown ? 'kemlock.acct.secretKey.hide' : 'kemlock.acct.secretKey.show'),
                      onPressed: _busy ? null : _toggleShown,
                      icon: Icon(_shown ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                    ),
                  ],
                ),
              ),
              if (_shown)
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: const Color(0xFFFFFFFF), borderRadius: BorderRadius.circular(16)),
                    child: QrImageView(
                      key: const ValueKey('secret-key-qr'),
                      data: sheet.toQrUri().toString(),
                      size: 176,
                      padding: EdgeInsets.zero,
                      backgroundColor: const Color(0xFFFFFFFF),
                      semanticsLabel: context.t('kemlock.acct.secretKey.qr'),
                    ),
                  ),
                ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('secret-key-copy'),
                    onPressed: _busy ? null : _copy,
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: Text(context.t('kemlock.acct.secretKey.copy')),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('secret-key-save'),
                    onPressed: _busy ? null : _save,
                    icon: const Icon(Icons.save_alt_rounded, size: 18),
                    label: Text(context.t('kemlock.acct.secretKey.save')),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('secret-key-print'),
                    onPressed: _busy ? null : _print,
                    icon: const Icon(Icons.print_outlined, size: 18),
                    label: Text(context.t('kemlock.acct.secretKey.print')),
                  ),
                ],
              ),
              SheetText(context.t('kemlock.acct.secretKey.saveWarning')),
              const Divider(),
              if (_confirmRemove) ...[
                AppAlert(severity: AlertSeverity.warning, child: Text(context.t('kemlock.acct.secretKey.removeWarning'))),
                Row(
                  spacing: 8,
                  children: [
                    FilledButton(
                      key: const ValueKey('secret-key-remove-confirm'),
                      style: FilledButton.styleFrom(backgroundColor: p.error, foregroundColor: p.onError),
                      onPressed: _busy ? null : _remove,
                      child: Text(context.t('kemlock.acct.secretKey.removeConfirm')),
                    ),
                    TextButton(
                      onPressed: _busy ? null : () => setState(() => _confirmRemove = false),
                      child: Text(context.t('changePw.cancel')),
                    ),
                  ],
                ),
              ] else
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    key: const ValueKey('secret-key-remove'),
                    style: TextButton.styleFrom(foregroundColor: p.error),
                    onPressed: _busy ? null : () => setState(() => _confirmRemove = true),
                    child: Text(context.t('kemlock.acct.secretKey.remove')),
                  ),
                ),
            ],
          ],
          if (_busy && _loaded) const LinearProgressIndicator(),
        ],
      ),
    );
  }

  /// The form for a phone that doesn't hold the key.
  List<Widget> _entry(BuildContext context) => [
    SheetText(context.t('kemlock.acct.secretKey.missing')),
    SecretKeyEntryFields(
      controller: _typed,
      enabled: !_busy,
      scanning: _scanning,
      onScanning: (on) => setState(() => _scanning = on),
      onScan: _scanned,
      onSubmit: () => _typed.text.trim().isEmpty ? null : unawaited(_store()),
    ),
    FilledButton(
      key: const ValueKey('secret-key-store'),
      onPressed: _busy || _typed.text.trim().isEmpty ? null : _store,
      child: Text(context.t('kemlock.acct.secretKey.store')),
    ),
  ];
}
