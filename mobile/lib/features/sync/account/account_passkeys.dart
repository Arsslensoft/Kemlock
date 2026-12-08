/// The account's passkeys (`GET /kem/v1/account/passkeys`): the credentials that sign in to the account, with their PRF copy
/// of the root key when they hold one, so a passkey with it also opens the vault. Listed, renamed and removed here.
///
/// Not here: a new passkey is made by a WebAuthn creation on the server's own address, which the phone's credential
/// provider integration and this app's security-key code can't do yet (they only answer a sign-in). The sheet says where to
/// add one.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../i18n/messages.dart';
import '../../../ui/ui.dart';
import '../kemlock/km_two_step_api.dart';
import '../sync_sheet_frame.dart';
import 'account_support.dart';

class KemlockPasskeysSheet extends ConsumerStatefulWidget {
  const KemlockPasskeysSheet({super.key});

  @override
  ConsumerState<KemlockPasskeysSheet> createState() => _KemlockPasskeysSheetState();
}

class _KemlockPasskeysSheetState extends ConsumerState<KemlockPasskeysSheet> with AccountRun<KemlockPasskeysSheet> {
  List<KmPasskeyRow>? _passkeys;
  String? _renaming;
  final _name = TextEditingController();

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
    unawaited(_load());
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _load({String? done}) async {
    final list = await run((connection, account) => KmTwoStepApi(connection).passkeys(), done: done);
    if (list != null && mounted) setState(() => _passkeys = list);
  }

  Future<void> _rename(KmPasskeyRow passkey) async {
    final name = _name.text.trim();
    final ok = await run((connection, account) => KmTwoStepApi(connection).renamePasskey(passkey.id, name).then((_) => true));
    if (ok == true && mounted) {
      setState(() => _renaming = null);
      await _load();
    }
  }

  Future<void> _remove(KmPasskeyRow passkey) async {
    final ok = await run((connection, account) => KmTwoStepApi(connection).removePasskey(passkey.id).then((_) => true));
    if (ok == true && mounted) await _load(done: context.t('kemlock.acct.passkeys.removed', {'name': passkey.name}));
  }

  String _when(DateTime? at) {
    if (at == null) return context.t('kemlock.devices.never');
    return DateFormat.yMMMd(Localizations.localeOf(context).toLanguageTag()).format(at.toLocal());
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final passkeys = _passkeys;
    return PopScope(
      canPop: !busy,
      child: SyncSheetFrame(
        icon: const Icon(Icons.fingerprint_rounded),
        title: context.t('kemlock.acct.passkeys.title'),
        actions: [accountClose(context, busy: busy)],
        children: [
          SheetText(context.t('kemlock.acct.passkeys.body')),
          ?alert,
          if (busy && passkeys == null) const LinearProgressIndicator(),
          if (passkeys != null && passkeys.isEmpty) SheetText(context.t('kemlock.acct.passkeys.none')),
          for (final passkey in passkeys ?? const <KmPasskeyRow>[])
            Column(
              key: ValueKey('passkey-${passkey.id}'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 4,
              children: [
                Row(
                  children: [
                    Expanded(child: Text(passkey.name, style: AppType.body1.copyWith(color: p.text, fontWeight: FontWeight.w600))),
                    if (passkey.prf) Text(context.t('kemlock.acct.passkeys.prf'), style: AppType.caption.copyWith(color: context.bmc.accentText)),
                  ],
                ),
                SheetText(context.t('kemlock.acct.passkeys.used', {'when': _when(passkey.lastUsedAt)})),
                if (_renaming == passkey.id) ...[
                  accountField(context, controller: _name, label: context.t('kemlock.acct.passkeys.name'), enabled: !busy, fieldKey: const ValueKey('passkey-name')),
                  Row(
                    spacing: 8,
                    children: [
                      FilledButton(
                        key: const ValueKey('passkey-rename-save'),
                        onPressed: busy || _name.text.trim().isEmpty ? null : () => _rename(passkey),
                        child: Text(context.t('kemlock.acct.passkeys.save')),
                      ),
                      TextButton(onPressed: busy ? null : () => setState(() => _renaming = null), child: Text(context.t('changePw.cancel'))),
                    ],
                  ),
                ] else
                  Wrap(
                    spacing: 8,
                    children: [
                      TextButton(
                        key: ValueKey('passkey-rename-${passkey.id}'),
                        onPressed: busy
                            ? null
                            : () => setState(() {
                                _renaming = passkey.id;
                                _name.text = passkey.name;
                              }),
                        child: Text(context.t('kemlock.acct.passkeys.rename')),
                      ),
                      TextButton(
                        key: ValueKey('passkey-remove-${passkey.id}'),
                        style: TextButton.styleFrom(foregroundColor: p.error),
                        onPressed: busy ? null : () => _remove(passkey),
                        child: Text(context.t('kemlock.acct.passkeys.remove')),
                      ),
                    ],
                  ),
              ],
            ),
          SheetText(context.t('kemlock.acct.passkeys.addElsewhere')),
          if (busy && passkeys != null) const LinearProgressIndicator(),
        ],
      ),
    );
  }
}
