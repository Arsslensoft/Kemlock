/// The account's passkeys (`GET /kem/v1/account/passkeys`): the credentials that sign in to the account, with their PRF copy
/// of the root key when they hold one, so a passkey with it also opens the vault. Listed, renamed and removed here.
///
/// A new passkey is made on the server's own connector page, in the system's browser sheet (`browser_passkey_creator.dart`):
/// WebAuthn binds a new credential to the origin of the page that makes it, so the app can't make one itself. An authenticator
/// that gives a PRF output also stores a wrap of the root key, which lets the passkey open the vault at sign-in.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../../i18n/messages.dart';
import '../../../ui/ui.dart';
import '../kemlock/km_two_step_api.dart';
import '../kemlock/km_webauthn_create.dart';
import '../sync_sheet_frame.dart';
import 'account_support.dart';
import 'browser_passkey_creator.dart';

class KemlockPasskeysSheet extends ConsumerStatefulWidget {
  const KemlockPasskeysSheet({super.key});

  @override
  ConsumerState<KemlockPasskeysSheet> createState() => _KemlockPasskeysSheetState();
}

class _KemlockPasskeysSheetState extends ConsumerState<KemlockPasskeysSheet> with AccountRun<KemlockPasskeysSheet> {
  List<KmPasskeyRow>? _passkeys;
  String? _renaming;
  final _name = TextEditingController();

  /// Whether a second step is on, so adding a passkey takes a fresh proof; unknown until the list is read.
  KmTwoStep? _twoStep;
  var _adding = false;
  var _sent = false;
  final _newName = TextEditingController();
  final _proof = TextEditingController();

  @override
  void initState() {
    super.initState();
    for (final controller in [_name, _newName, _proof]) {
      controller.addListener(() => setState(() {}));
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    _name.dispose();
    _newName.dispose();
    _proof.dispose();
    super.dispose();
  }

  Future<void> _load({String? done}) async {
    final loaded = await run((connection, account) async {
      final api = KmTwoStepApi(connection);
      final list = await api.passkeys();
      // Best effort: without it, adding asks for a proof only if the server then wants one
      final steps = await api.list().then<KmTwoStep?>((steps) => steps, onError: (Object _) => null);
      return (list, steps);
    }, done: done);
    if (loaded != null && mounted) {
      setState(() {
        _passkeys = loaded.$1;
        _twoStep = loaded.$2;
      });
    }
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

  Future<void> _mailProof() async {
    final sent = await run((connection, account) => KmTwoStepApi(connection).mailProof().then((_) => true));
    if (sent == true && mounted) setState(() => _sent = true);
  }

  Future<void> _add() async {
    final name = _newName.text.trim().isEmpty ? context.t('kemlock.acct.passkeys.defaultName') : _newName.text.trim();
    final proof = _proof.text.trim();
    final made = await run((connection, account) async {
      final enrol = KmWebauthnEnrol(connection: connection, account: account, creator: ref.read(kemlockPasskeyCreatorProvider));
      return (await enrol.addPasskey(name, proof: proof.isEmpty ? null : proof),);
    });
    if (made == null || !mounted) return;
    setState(() {
      _adding = false;
      _newName.clear();
      _proof.clear();
    });
    // A null passkey is the person dismissing the prompt: nothing was stored
    if (made.$1 != null) await _load(done: context.t('kemlock.acct.passkeys.added', {'name': made.$1!.name}));
  }

  String _when(DateTime? at) {
    if (at == null) return context.t('kemlock.devices.never');
    return DateFormat.yMMMd(Localizations.localeOf(context).toLanguageTag()).format(at.toLocal());
  }

  List<Widget> _addForm(BuildContext context) {
    final proofNeeded = _twoStep?.anyOn ?? false;
    if (!_adding) {
      return [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton(
            key: const ValueKey('passkey-add'),
            onPressed: busy ? null : () => setState(() => _adding = true),
            child: Text(context.t('kemlock.acct.passkeys.add')),
          ),
        ),
      ];
    }
    return [
      SheetText(context.t('kemlock.acct.passkeys.addBody')),
      accountField(
        context,
        controller: _newName,
        label: context.t('kemlock.acct.passkeys.name'),
        helper: context.t('kemlock.acct.passkeys.defaultName'),
        enabled: !busy,
        fieldKey: const ValueKey('passkey-new-name'),
      ),
      if (proofNeeded)
        ProofField(controller: _proof, enabled: !busy, onSend: _mailProof, sent: _sent, canSend: _twoStep?.emailOffered ?? true),
      if (busy) SheetText(context.t('kemlock.acct.passkeys.waiting')),
      Row(
        spacing: 8,
        children: [
          FilledButton(
            key: const ValueKey('passkey-make'),
            onPressed: busy || (proofNeeded && _proof.text.trim().isEmpty) ? null : _add,
            child: Text(context.t('kemlock.acct.passkeys.make')),
          ),
          if (busy)
            TextButton(
              key: const ValueKey('passkey-add-cancel'),
              onPressed: () => unawaited(ref.read(kemlockPasskeyCreatorProvider).cancel()),
              child: Text(context.t('changePw.cancel')),
            )
          else
            TextButton(onPressed: () => setState(() => _adding = false), child: Text(context.t('changePw.cancel'))),
        ],
      ),
    ];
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
                    Expanded(
                      child: Text(
                        passkey.name,
                        style: AppType.body1.copyWith(color: p.text, fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (passkey.prf)
                      Text(context.t('kemlock.acct.passkeys.prf'), style: AppType.caption.copyWith(color: context.bmc.accentText)),
                  ],
                ),
                SheetText(context.t('kemlock.acct.passkeys.used', {'when': _when(passkey.lastUsedAt)})),
                if (_renaming == passkey.id) ...[
                  accountField(
                    context,
                    controller: _name,
                    label: context.t('kemlock.acct.passkeys.name'),
                    enabled: !busy,
                    fieldKey: const ValueKey('passkey-name'),
                  ),
                  Row(
                    spacing: 8,
                    children: [
                      FilledButton(
                        key: const ValueKey('passkey-rename-save'),
                        onPressed: busy || _name.text.trim().isEmpty ? null : () => _rename(passkey),
                        child: Text(context.t('kemlock.acct.passkeys.save')),
                      ),
                      TextButton(
                        onPressed: busy ? null : () => setState(() => _renaming = null),
                        child: Text(context.t('changePw.cancel')),
                      ),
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
          if (passkeys != null && passkeys.length < 5) ..._addForm(context),
          if (busy && passkeys != null) const LinearProgressIndicator(),
        ],
      ),
    );
  }
}
