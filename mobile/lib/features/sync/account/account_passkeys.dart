/// The account's passkeys (`GET /kem/v1/account/passkeys`): the credentials that sign in to the account, with their PRF copy
/// of the root key when they hold one, so a passkey with it also opens the vault. Listed, renamed and removed here.
///
/// A new passkey is made on the server's own connector page, in the system's browser sheet (`browser_passkey_creator.dart`):
/// WebAuthn binds a new credential to the origin of the page that makes it, so the app can't make one itself. An authenticator
/// that gives a PRF output also stores a wrap of the root key, which lets the passkey open the vault at sign-in.
///
/// Adding or removing a passkey takes a fresh proof: the master password proved again while no second step is on, a code of a
/// step that is on, or a passkey assertion (`POST /account/two-factor/proof/webauthn/options`).
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../../i18n/messages.dart';
import '../../../ui/ui.dart';
import '../../../vault/vault_controller.dart';
import '../kemlock/km_account_changes.dart' show KmAccountError, KmAccountIssue;
import '../kemlock/km_two_step_api.dart';
import '../kemlock/km_webauthn_create.dart';
import '../sync_sheet_frame.dart';
import 'account_support.dart';
import 'browser_passkey_creator.dart';
import 'refused_passkey.dart';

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
  final _password = TextEditingController();
  var _proofMode = ProofMode.password;
  var _hasPassword = true;
  var _phonePasskeys = true;

  /// The passkey being removed, which asks for its proof first.
  String? _removing;

  @override
  void initState() {
    super.initState();
    for (final controller in [_name, _newName, _proof, _password]) {
      controller.addListener(() => setState(() {}));
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    _name.dispose();
    _newName.dispose();
    _proof.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _load({String? done}) async {
    final loaded = await run((connection, account) async {
      final api = KmTwoStepApi(connection);
      final list = await api.passkeys();
      // Best effort: without it, adding asks for a proof only if the server then wants one
      final steps = await api.list().then<KmTwoStep?>((steps) => steps, onError: (Object _) => null);
      return (list, steps, await accountHasPassword(ref, connection), await phoneHasPasskeys(ref));
    }, done: done);
    if (loaded != null && mounted) {
      setState(() {
        _passkeys = loaded.$1;
        _twoStep = loaded.$2;
        _hasPassword = loaded.$3;
        _phonePasskeys = loaded.$4;
        _resetProofMode();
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

  /// Whether the master password may be the proof: the account has one and no second step is on (beside one the server refuses it).
  bool get _passwordProves => _hasPassword && !(_twoStep?.anyOn ?? false);

  bool get _hasPasskeys => _passkeys?.isNotEmpty ?? false;

  bool get _hasWebauthnProof => _hasPasskeys || (_twoStep?.enabled('webauthn') ?? false);

  /// Whether the account has anything to prove with (matching the server's `can_prove`): a password, a second step, or a passkey.
  bool get _proofOwed => _passwordProves || (_twoStep?.anyOn ?? false) || _hasPasskeys;

  ProofMode get _activeProofMode => resolveProofMode(_proofMode, passwordAllowed: _passwordProves, passkeyAllowed: _hasWebauthnProof);

  void _resetProofMode() {
    _proofMode = defaultProofMode(
      passwordAllowed: _passwordProves,
      twoStepOn: _twoStep?.anyOn ?? false,
      passkeyAllowed: _hasWebauthnProof,
      codeBeforeKey: !_phonePasskeys && (_twoStep?.emailOffered ?? false),
    );
  }

  TypedProof get _typed => switch (_activeProofMode) {
    ProofMode.password => TypedProof(password: _password.text),
    ProofMode.passkey => const TypedProof(passkey: true),
    ProofMode.code => TypedProof(code: _proof.text),
  };

  bool get _proofGiven => !_proofOwed || !_typed.isEmpty;

  /// The password was only for the call that just ran.
  void _forgetProof() {
    if (!mounted) return;
    _password.clear();
    _proof.clear();
  }

  Widget _freshProof() => FreshProofFields(
    code: _proof,
    password: _password,
    mode: _proofMode,
    onMode: (mode) => setState(() => _proofMode = mode),
    passwordAllowed: _passwordProves,
    passkeyAllowed: _hasWebauthnProof,
    enabled: !busy,
    onSend: _mailProof,
    sent: _sent,
    canSend: _twoStep?.emailOffered ?? true,
  );

  /// Removes [passkey] with the fresh proof chosen under it.
  Future<void> _remove(KmPasskeyRow passkey) async {
    final typed = _typed;
    if (typed.isEmpty) return;
    final ok = await run((connection, account) {
      final proof = freshProofOf(context, ref, connection, typed);
      if (proof == null) throw const KmAccountError(KmAccountIssue.proofNeeded);
      return KmTwoStepApi(connection).removePasskey(passkey.id, proof).then((_) => true);
    });
    _forgetProof();
    if (ok == true && mounted) {
      setState(() => _removing = null);
      await _load(done: context.t('kemlock.acct.passkeys.removed', {'name': passkey.name}));
    }
  }

  Future<void> _mailProof() async {
    final sent = await run((connection, account) => KmTwoStepApi(connection).mailProof().then((_) => true));
    if (sent == true && mounted) setState(() => _sent = true);
  }

  Future<void> _add() async {
    final name = _newName.text.trim().isEmpty ? context.t('kemlock.acct.passkeys.defaultName') : _newName.text.trim();
    final typed = _typed;
    final creator = RecordingPasskeyCreator(
      ref.read(kemlockPasskeyCreatorProvider),
      held: ref.read(vaultControllerProvider.notifier).passkeyIds,
    );
    final made = await run((connection, account) async {
      // A wrong password is found before a credential is made, which it would leave on the device with nothing storing it
      await checkPasswordFirst(ref, connection, typed);
      if (!mounted) return (null,);
      final enrol = KmWebauthnEnrol(connection: connection, account: account, creator: creator);
      // The proof is made after the authenticator was touched, right before the request: its state or challenge is short-lived
      return (await enrol.addPasskey(name, proof: freshProofOf(context, ref, connection, typed)),);
    });
    _forgetProof();
    if (made == null && mounted && error != null) {
      final shown = await afterRefusedPasskey(ref, creator, error!);
      if (mounted) setState(() => error = shown);
    }
    if (made == null || !mounted) return;
    setState(() {
      _adding = false;
      _newName.clear();
    });
    // A null passkey is the person dismissing the prompt: nothing was stored
    if (made.$1 != null) await _load(done: context.t('kemlock.acct.passkeys.added', {'name': made.$1!.name}));
  }

  String _when(DateTime? at) {
    if (at == null) return context.t('kemlock.devices.never');
    return DateFormat.yMMMd(Localizations.localeOf(context).toLanguageTag()).format(at.toLocal());
  }

  List<Widget> _addForm(BuildContext context) {
    if (!_adding) {
      return [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton(
            key: const ValueKey('passkey-add'),
            onPressed: busy
                ? null
                : () => setState(() {
                    _adding = true;
                    _removing = null;
                    _forgetProof();
                    _resetProofMode();
                    _sent = false;
                  }),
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
      if (_proofOwed) _freshProof(),
      if (busy) SheetText(context.t('kemlock.acct.passkeys.waiting')),
      Row(
        spacing: 8,
        children: [
          FilledButton(
            key: const ValueKey('passkey-make'),
            onPressed: busy || !_proofGiven ? null : _add,
            child: Text(context.t('kemlock.acct.passkeys.make')),
          ),
          if (busy)
            TextButton(
              key: const ValueKey('passkey-add-cancel'),
              onPressed: () => unawaited(ref.read(kemlockPasskeyCreatorProvider).cancel()),
              child: Text(context.t('changePw.cancel')),
            )
          else
            TextButton(
              onPressed: () => setState(() {
                _adding = false;
                _forgetProof();
              }),
              child: Text(context.t('changePw.cancel')),
            ),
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
                        onPressed: busy
                            ? null
                            : () => setState(() {
                                _removing = _removing == passkey.id ? null : passkey.id;
                                _adding = false;
                                _forgetProof();
                                _resetProofMode();
                                _sent = false;
                              }),
                        child: Text(context.t('kemlock.acct.passkeys.remove')),
                      ),
                    ],
                  ),
                if (_removing == passkey.id) ...[
                  SheetText(context.t('kemlock.acct.passkeys.removeBody')),
                  _freshProof(),
                  Row(
                    spacing: 8,
                    children: [
                      FilledButton(
                        key: ValueKey('passkey-remove-confirm-${passkey.id}'),
                        style: FilledButton.styleFrom(backgroundColor: p.error),
                        onPressed: busy || _typed.isEmpty ? null : () => _remove(passkey),
                        child: Text(context.t('kemlock.acct.passkeys.removeConfirm')),
                      ),
                      TextButton(
                        onPressed: busy ? null : () => setState(() => _removing = null),
                        child: Text(context.t('changePw.cancel')),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          if (passkeys != null && passkeys.length < 5) ..._addForm(context),
          if (busy && passkeys != null) const LinearProgressIndicator(),
        ],
      ),
    );
  }
}
