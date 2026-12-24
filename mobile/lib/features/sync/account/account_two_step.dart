/// Two-step login of the Klavidor Server account, as the phone sets it up (`km_two_step_api.dart`): the authenticator app
/// (a QR code and a secret, turned on by a code from the app), the code mailed to an address, the security keys the
/// account holds (listed, and removed here), and the recovery code. A session alone may turn the first step on; beside a
/// step that is on, each change takes a fresh proof: a code of a step that is on, mailed on request, or the recovery code. Adding a
/// second step or a security key always takes one: the master password proved again while no step is on, else such a code.
///
/// A new security key is made on the server's own connector page, in the system's browser sheet (`browser_passkey_creator.dart`):
/// WebAuthn binds a new credential to the origin of the page that makes it, so the app can't make one itself. YubiKey OTP and Duo
/// are not supported by the server at all (a YubiKey is a security key, FIDO2), so an account that lists them is told so.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../i18n/messages.dart';
import '../../../ui/ui.dart';
import '../../../vault/vault_controller.dart';
import '../kemlock/km_api.dart';
import '../kemlock/km_fresh_proof.dart';
import '../kemlock/km_two_step_api.dart';
import '../kemlock/km_webauthn_create.dart';
import '../sync_sheet_frame.dart';
import 'account_support.dart';
import 'browser_passkey_creator.dart';
import 'refused_passkey.dart';

/// The secret of an authenticator app in groups of four, easier to type from a screen.
String groupSecret(String secret) => secret.replaceAll(RegExp(r'\s+'), '').replaceAllMapped(RegExp('.{4}'), (m) => '${m[0]} ').trim();

enum _Step { list, totp, email, proof, recovery, addKey }

/// What a proof is being asked for. [recoveryPassword] is the recovery code while no second step is on: the server wants a fresh
/// proof then too, and the master password proved again is the one there is.
enum _Proof { totpOff, emailOff, keyRemove, recovery, recoveryPassword }

class KemlockTwoStepSheet extends ConsumerStatefulWidget {
  const KemlockTwoStepSheet({super.key});

  @override
  ConsumerState<KemlockTwoStepSheet> createState() => _KemlockTwoStepSheetState();
}

class _KemlockTwoStepSheetState extends ConsumerState<KemlockTwoStepSheet> with AccountRun<KemlockTwoStepSheet> {
  var _step = _Step.list;
  KmTwoStep? _list;
  List<KmSecurityKey> _keys = const [];
  KmTotpEnrolment? _totp;
  _Proof? _asking;
  int _slot = 0;
  String? _code;
  var _sent = false;
  var _codeMailed = false;
  final _input = TextEditingController();
  final _address = TextEditingController();
  final _proof = TextEditingController();
  final _password = TextEditingController();
  var _proofMode = ProofMode.password;
  var _usePasskeyProof = false;
  var _hasPassword = true;
  var _phonePasskeys = true;

  /// How many passkeys the account holds, or null while unknown (or when the list can't be read).
  int? _passkeyCount;
  final _keyName = TextEditingController();

  @override
  void initState() {
    super.initState();
    for (final controller in [_input, _address, _proof, _password, _keyName]) {
      controller.addListener(() => setState(() {}));
    }
    final email = kemlockTargetOf(ref)?.email;
    if (email != null) _address.text = email;
    unawaited(_load());
  }

  @override
  void dispose() {
    for (final controller in [_input, _address, _proof, _password, _keyName]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final loaded = await run((connection, account) async {
      final api = KmTwoStepApi(connection);
      final list = await api.list();
      final keys = list.enabled('webauthn') || list.methods.any((m) => m.method == 'webauthn')
          ? (await api.securityKeys()).keys
          : const <KmSecurityKey>[];
      // Best effort: only the hint of an account with nothing to prove it with needs it
      final passkeys = await api.passkeys().then<int?>((rows) => rows.length, onError: (Object _) => null);
      return (list, keys, await accountHasPassword(ref, connection), passkeys, await phoneHasPasskeys(ref));
    }, keepNotice: true);
    if (loaded != null && mounted) {
      setState(() {
        _list = loaded.$1;
        _keys = loaded.$2;
        _hasPassword = loaded.$3;
        _passkeyCount = loaded.$4;
        _phonePasskeys = loaded.$5;
        _resetProofMode();
      });
    }
  }

  void _go(_Step step) => setState(() {
    _step = step;
    error = null;
    notice = null;
    _input.clear();
    _proof.clear();
    _password.clear();
    _resetProofMode();
    _usePasskeyProof = false;
  });

  /// Whether the master password may be the proof of a change that adds a step or a key: no second step is on, and the account has a
  /// password. Beside a step that is on the server refuses the password, so the field is a code alone.
  bool get _passwordProves => _hasPassword && !(_list?.anyOn ?? false);

  bool get _hasPasskeys => (_passkeyCount ?? 0) > 0;

  bool get _hasWebauthnProof => _hasPasskeys || (_list?.enabled('webauthn') ?? false);

  ProofMode get _activeProofMode => resolveProofMode(_proofMode, passwordAllowed: _passwordProves, passkeyAllowed: _hasWebauthnProof);

  void _resetProofMode() {
    _proofMode = defaultProofMode(
      passwordAllowed: _passwordProves,
      twoStepOn: _list?.anyOn ?? false,
      passkeyAllowed: _hasWebauthnProof,
      codeBeforeKey: !_phonePasskeys && (_list?.emailOffered ?? false),
    );
  }

  /// What the person chose as the fresh proof of an addition, and whether the button may go: a proof is always asked while the account
  /// has anything to prove with (a password, a step that is on, or a passkey).
  TypedProof get _typed => switch (_activeProofMode) {
    ProofMode.password => TypedProof(password: _password.text),
    ProofMode.passkey => const TypedProof(passkey: true),
    ProofMode.code => TypedProof(code: _proof.text),
  };

  /// An account with no password, no second step and no passkey has nothing to prove it is the owner with, so the server adds no
  /// second step or security key to it: a passkey comes first.
  bool get _nothingToProve => _list != null && !_hasPassword && !_list!.anyOn && _passkeyCount == 0;

  bool get _proofOwed => _passwordProves || (_list?.anyOn ?? false) || _hasPasskeys;

  bool get _proofGiven => !_proofOwed || !_typed.isEmpty;

  /// Ends what holds the password: it was only for the call that just ran.
  void _forgetPassword() {
    if (mounted) _password.clear();
  }

  Widget _freshProof({bool canSend = true}) => FreshProofFields(
    code: _proof,
    password: _password,
    mode: _proofMode,
    onMode: (mode) => setState(() => _proofMode = mode),
    passwordAllowed: _passwordProves,
    passkeyAllowed: _hasWebauthnProof,
    enabled: !busy,
    onSend: _mailProof,
    sent: _sent,
    canSend: canSend,
  );

  // ─── The authenticator app ──────────────────────────────────────────

  Future<void> _totpBegin() async {
    final enrolment = await run((connection, account) => KmTwoStepApi(connection).totpBegin());
    if (enrolment != null && mounted) {
      _go(_Step.totp);
      setState(() => _totp = enrolment);
    }
  }

  Future<void> _totpConfirm() async {
    final typed = _typed;
    final done = await run(
      (connection, account) =>
          KmTwoStepApi(connection).totpConfirm(_input.text, proof: freshProofOf(context, ref, connection, typed)).then((_) => true),
    );
    _forgetPassword();
    if (done == true && mounted) {
      _go(_Step.list);
      setState(() {
        _totp = null;
        notice = context.t('kemlock.acct.twoStep.totpOn');
      });
      unawaited(_load());
    }
  }

  // ─── The code mailed to an address ──────────────────────────────────

  Future<void> _emailBegin() async {
    final done = await run((connection, account) => KmTwoStepApi(connection).emailBegin(_address.text).then((_) => true));
    if (done == true && mounted) setState(() => _codeMailed = true);
  }

  Future<void> _emailConfirm() async {
    final typed = _typed;
    final done = await run(
      (connection, account) =>
          KmTwoStepApi(connection)
              .emailConfirm(_address.text, _input.text, proof: freshProofOf(context, ref, connection, typed))
              .then((_) => true),
    );
    _forgetPassword();
    if (done == true && mounted) {
      _go(_Step.list);
      setState(() {
        _codeMailed = false;
        notice = context.t('kemlock.acct.twoStep.emailOn');
      });
      unawaited(_load());
    }
  }

  // ─── A fresh proof, for what turns a step off or shows the recovery code ───

  void _ask(_Proof what, {int slot = 0}) {
    _go(_Step.proof);
    setState(() {
      _asking = what;
      _slot = slot;
      _sent = false;
    });
  }

  Future<void> _mailProof() async {
    final sent = await run((connection, account) => KmTwoStepApi(connection).mailProof().then((_) => true));
    if (sent == true && mounted) setState(() => _sent = true);
  }

  bool get _proofCanUsePasskey =>
      _hasWebauthnProof && (_asking == _Proof.totpOff || _asking == _Proof.emailOff || _asking == _Proof.keyRemove);

  Future<void> _prove() async {
    final what = _asking;
    if (what == null) return;
    // A password is never trimmed: it is taken as typed
    final proof = what == _Proof.recoveryPassword ? _proof.text : _proof.text.trim();
    final byPasskey = _usePasskeyProof && _proofCanUsePasskey;
    final done = await run((connection, account) async {
      final api = KmTwoStepApi(connection);
      KmFreshProof fresh() => byPasskey
          ? KmFreshProof.later(() async => KmFreshProof.webauthn(await proveWebauthn(context, ref, connection)))
          : KmFreshProof.code(proof);
      switch (what) {
        case _Proof.totpOff:
          await api.totpOff(fresh());
          return '';
        case _Proof.emailOff:
          await api.emailOff(fresh());
          return '';
        case _Proof.keyRemove:
          await api.securityKeyRemove(_slot, fresh());
          return '';
        case _Proof.recovery:
          return (await api.recoveryCode(proof: proof)) ?? '';
        case _Proof.recoveryPassword:
          return (await _recoveryWithPassword(api, connection, proof)) ?? '';
      }
    });
    if (!mounted || done == null) return;
    if (what == _Proof.recovery || what == _Proof.recoveryPassword) {
      _go(_Step.recovery);
      setState(() => _code = done);
    } else {
      _go(_Step.list);
      setState(() => notice = context.t('kemlock.acct.twoStep.turnedOff'));
      unawaited(_load());
    }
  }

  /// The recovery code with the master password proved again (`proveCurrent`, with the Secret Key this phone holds), for an account
  /// with no second step on: the server's `require_proof_for_recovery_code` always wants a fresh proof.
  Future<String?> _recoveryWithPassword(KmTwoStepApi api, KmConnection connection, String password) async {
    return api.recoveryCode(passwordProof: await provePassword(ref, connection, password));
  }

  Future<void> _showRecovery() async {
    // Master password proves only when the account has one and no second step is on; otherwise ask for a mailed or step code
    _ask(_passwordProves ? _Proof.recoveryPassword : _Proof.recovery);
  }

  // ─── A new security key, made on the server's connector page ───────────

  Future<void> _addKey() async {
    final name = _keyName.text.trim().isEmpty ? context.t('kemlock.acct.twoStep.keyDefault') : _keyName.text.trim();
    final typed = _typed;
    final creator = RecordingPasskeyCreator(
      ref.read(kemlockPasskeyCreatorProvider),
      held: ref.read(vaultControllerProvider.notifier).passkeyIds,
    );
    final made = await run((connection, account) async {
      // A wrong password is found before the key is touched, not after
      await checkPasswordFirst(ref, connection, typed);
      if (!mounted) return (null,);
      final enrol = KmWebauthnEnrol(connection: connection, account: account, creator: creator);
      // The proof is made after the key was touched, right before the confirmation: its state or challenge is short-lived
      return (await enrol.addSecurityKey(name, proof: freshProofOf(context, ref, connection, typed)),);
    });
    _forgetPassword();
    if (made == null && mounted && error != null) {
      final shown = await afterRefusedPasskey(ref, creator, error!);
      if (mounted) setState(() => error = shown);
    }
    // A null answer is an error, already shown; a null key list is the person dismissing the prompt: nothing was stored
    if (made == null || !mounted) return;
    if (made.$1 == null) {
      _go(_Step.list);
      return;
    }
    _go(_Step.list);
    setState(() => notice = context.t('kemlock.acct.twoStep.keyAdded'));
    unawaited(_load());
  }

  // ─── Views ──────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final (children, actions) = switch (_step) {
      _Step.list => (_listView(context), <Widget>[accountClose(context, busy: busy)]),
      _Step.totp => _totpView(context),
      _Step.email => _emailView(context),
      _Step.proof => _proofView(context),
      _Step.recovery => _recoveryView(context),
      _Step.addKey => _addKeyView(context),
    };
    return PopScope(
      canPop: !busy,
      child: SyncSheetFrame(
        icon: const Icon(Icons.verified_user_outlined),
        title: context.t('kemlock.acct.twoStep.title'),
        actions: actions,
        children: [?alert, ...children, if (busy) const LinearProgressIndicator()],
      ),
    );
  }

  Widget _back() => TextButton(onPressed: busy ? null : () => _go(_Step.list), child: Text(context.t('kemlock.back')));

  Widget _row(BuildContext context, {required String title, required String status, required List<Widget> actions}) {
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 4,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: AppType.body1.copyWith(color: p.text, fontWeight: FontWeight.w600),
              ),
            ),
            Text(status, style: AppType.caption.copyWith(color: p.textSecondary)),
          ],
        ),
        Wrap(spacing: 8, children: actions),
      ],
    );
  }

  List<Widget> _listView(BuildContext context) {
    final list = _list;
    if (list == null) return [SheetText(context.t('kemlock.acct.twoStep.body'))];
    final p = context.palette;
    final totp = list.enabled('totp');
    final email = list.enabled('email');
    final keys = list.enabled('webauthn');
    final leftovers = [
      for (final method in list.methods)
        if (!method.managed && method.enabled) method.method,
    ];
    return [
      SheetText(context.t('kemlock.acct.twoStep.body')),
      if (_nothingToProve)
        AppAlert(
          key: const ValueKey('twostep-add-passkey-first'),
          severity: AlertSeverity.info,
          child: Text(context.t('kemlock.acct.twoStep.addPasskeyFirst')),
        ),
      _row(
        context,
        title: context.t('kemlock.step.totp'),
        status: context.t(totp ? 'kemlock.acct.twoStep.statusOn' : 'kemlock.acct.twoStep.statusOff'),
        actions: [
          if (totp)
            TextButton(
              key: const ValueKey('twostep-totp-off'),
              style: TextButton.styleFrom(foregroundColor: p.error),
              onPressed: busy ? null : () => _ask(_Proof.totpOff),
              child: Text(context.t('kemlock.acct.twoStep.turnOff')),
            )
          else
            OutlinedButton(
              key: const ValueKey('twostep-totp-on'),
              onPressed: busy || _nothingToProve ? null : _totpBegin,
              child: Text(context.t('kemlock.acct.twoStep.turnOn')),
            ),
        ],
      ),
      _row(
        context,
        title: context.t('kemlock.step.email'),
        status: email ? (list.email ?? context.t('kemlock.acct.twoStep.statusOn')) : context.t('kemlock.acct.twoStep.statusOff'),
        actions: [
          if (email)
            TextButton(
              key: const ValueKey('twostep-email-off'),
              style: TextButton.styleFrom(foregroundColor: p.error),
              onPressed: busy ? null : () => _ask(_Proof.emailOff),
              child: Text(context.t('kemlock.acct.twoStep.turnOff')),
            )
          else if (list.emailOffered)
            OutlinedButton(
              key: const ValueKey('twostep-email-on'),
              onPressed: busy || _nothingToProve ? null : () => _go(_Step.email),
              child: Text(context.t('kemlock.acct.twoStep.turnOn')),
            )
          else
            Text(context.t('kemlock.acct.twoStep.emailNotOffered'), style: AppType.caption.copyWith(color: p.textSecondary)),
        ],
      ),
      _row(
        context,
        title: context.t('kemlock.step.securityKey'),
        status: context.t(keys ? 'kemlock.acct.twoStep.statusOn' : 'kemlock.acct.twoStep.statusOff'),
        actions: const [],
      ),
      for (final key in _keys)
        Row(
          children: [
            Expanded(
              child: Text(key.name, style: AppType.body2.copyWith(color: p.text)),
            ),
            TextButton(
              key: ValueKey('twostep-key-remove-${key.slot}'),
              style: TextButton.styleFrom(foregroundColor: p.error),
              onPressed: busy ? null : () => _ask(_Proof.keyRemove, slot: key.slot),
              child: Text(context.t('kemlock.acct.twoStep.removeKey')),
            ),
          ],
        ),
      if (_keys.length < 5)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton(
            key: const ValueKey('twostep-key-add'),
            onPressed: busy || _nothingToProve ? null : () => _go(_Step.addKey),
            child: Text(context.t('kemlock.acct.twoStep.addKey')),
          ),
        ),
      if (leftovers.isNotEmpty)
        AppAlert(
          severity: AlertSeverity.info,
          child: Text(context.t('kemlock.acct.twoStep.unsupported', {'methods': leftovers.join(', ')})),
        ),
      const Divider(),
      _row(
        context,
        title: context.t('kemlock.acct.twoStep.recovery'),
        status: context.t(list.recoveryCodes ? 'kemlock.acct.twoStep.recoveryHave' : 'kemlock.acct.twoStep.recoveryNone'),
        actions: [
          OutlinedButton(
            key: const ValueKey('twostep-recovery'),
            onPressed: busy ? null : _showRecovery,
            child: Text(context.t(list.recoveryCodes ? 'kemlock.acct.twoStep.recoveryShow' : 'kemlock.acct.twoStep.recoveryMake')),
          ),
        ],
      ),
    ];
  }

  (List<Widget>, List<Widget>) _totpView(BuildContext context) {
    final totp = _totp;
    return (
      [
        SheetText(context.t('kemlock.acct.twoStep.totpBody')),
        if (totp != null) ...[
          Center(
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: const Color(0xFFFFFFFF), borderRadius: BorderRadius.circular(16)),
              child: QrImageView(
                data: totp.uri,
                size: 176,
                padding: EdgeInsets.zero,
                backgroundColor: const Color(0xFFFFFFFF),
                semanticsLabel: context.t('kemlock.acct.twoStep.totpQr'),
              ),
            ),
          ),
          SheetText(context.t('kemlock.acct.twoStep.totpSecret')),
          SecretSelection(
            child: SelectableText(
              groupSecret(totp.secret),
              style: AppType.mono(fontSize: 15, color: context.palette.text),
              contextMenuBuilder: secretTextMenu,
            ),
          ),
        ],
        accountField(
          context,
          controller: _input,
          label: context.t('kemlock.step.code'),
          enabled: !busy,
          keyboard: TextInputType.number,
          autofill: const [AutofillHints.oneTimeCode],
          fieldKey: const ValueKey('twostep-code'),
        ),
        if (_proofOwed) _freshProof(),
      ],
      [
        _back(),
        FilledButton(
          key: const ValueKey('twostep-totp-confirm'),
          onPressed: busy || _input.text.trim().isEmpty || !_proofGiven ? null : _totpConfirm,
          child: Text(context.t('kemlock.acct.twoStep.confirm')),
        ),
      ],
    );
  }

  (List<Widget>, List<Widget>) _emailView(BuildContext context) {
    return (
      [
        SheetText(context.t('kemlock.acct.twoStep.emailBody')),
        accountField(
          context,
          controller: _address,
          label: context.t('kemlock.acct.twoStep.emailAddress'),
          enabled: !busy && !_codeMailed,
          keyboard: TextInputType.emailAddress,
          fieldKey: const ValueKey('twostep-address'),
        ),
        if (_codeMailed) ...[
          SheetText(context.t('kemlock.acct.twoStep.emailSent', {'email': _address.text.trim()})),
          accountField(
            context,
            controller: _input,
            label: context.t('kemlock.step.code'),
            enabled: !busy,
            keyboard: TextInputType.number,
            autofill: const [AutofillHints.oneTimeCode],
            fieldKey: const ValueKey('twostep-code'),
          ),
          if (_proofOwed) _freshProof(),
        ],
      ],
      [
        _back(),
        if (!_codeMailed)
          FilledButton(
            key: const ValueKey('twostep-email-send'),
            onPressed: busy || !_address.text.contains('@') ? null : _emailBegin,
            child: Text(context.t('kemlock.step.send')),
          )
        else
          FilledButton(
            key: const ValueKey('twostep-email-confirm'),
            onPressed: busy || _input.text.trim().isEmpty || !_proofGiven ? null : _emailConfirm,
            child: Text(context.t('kemlock.acct.twoStep.confirm')),
          ),
      ],
    );
  }

  (List<Widget>, List<Widget>) _addKeyView(BuildContext context) {
    return (
      [
        SheetText(context.t('kemlock.acct.twoStep.addKeyBody')),
        accountField(
          context,
          controller: _keyName,
          label: context.t('kemlock.acct.twoStep.keyName'),
          helper: context.t('kemlock.acct.twoStep.keyDefault'),
          enabled: !busy,
          fieldKey: const ValueKey('twostep-key-name'),
        ),
        if (_proofOwed) _freshProof(canSend: _list?.emailOffered ?? true),
        if (busy) SheetText(context.t('kemlock.acct.twoStep.keyWaiting')),
      ],
      [
        if (busy)
          TextButton(
            key: const ValueKey('twostep-key-cancel'),
            onPressed: () => unawaited(ref.read(kemlockPasskeyCreatorProvider).cancel()),
            child: Text(context.t('changePw.cancel')),
          )
        else
          _back(),
        FilledButton(
          key: const ValueKey('twostep-key-make'),
          onPressed: busy || !_proofGiven ? null : _addKey,
          child: Text(context.t('kemlock.acct.twoStep.addKeyMake')),
        ),
      ],
    );
  }

  (List<Widget>, List<Widget>) _proofView(BuildContext context) {
    final byPasskey = _usePasskeyProof && _proofCanUsePasskey;
    return (
      [
        if (_asking == _Proof.recoveryPassword) ...[
          SheetText(context.t('kemlock.acct.twoStep.recoveryPasswordBody')),
          accountField(
            context,
            controller: _proof,
            label: context.t('kemlock.acct.password.current'),
            enabled: !busy,
            obscure: true,
            autofill: const [AutofillHints.password],
            fieldKey: const ValueKey('twostep-password'),
          ),
        ] else if (byPasskey) ...[
          SheetText(context.t('kemlock.acct.proof.passkeyBody'), key: const ValueKey('account-proof-passkey')),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: const ValueKey('account-proof-use-code'),
              onPressed: busy ? null : () => setState(() => _usePasskeyProof = false),
              child: Text(context.t('kemlock.acct.proof.useCode')),
            ),
          ),
        ] else ...[
          SheetText(context.t('kemlock.acct.twoStep.proofBody')),
          ProofField(controller: _proof, enabled: !busy, onSend: _mailProof, sent: _sent, canSend: _list?.emailOffered ?? true),
          if (_proofCanUsePasskey)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const ValueKey('account-proof-use-passkey'),
                onPressed: busy ? null : () => setState(() => _usePasskeyProof = true),
                child: Text(context.t('kemlock.acct.proof.usePasskey')),
              ),
            ),
        ],
      ],
      [
        _back(),
        FilledButton(
          key: const ValueKey('twostep-prove'),
          onPressed: busy || (!byPasskey && _proof.text.trim().isEmpty) ? null : _prove,
          child: Text(context.t('kemlock.continue')),
        ),
      ],
    );
  }

  (List<Widget>, List<Widget>) _recoveryView(BuildContext context) {
    final code = _code;
    return (
      [
        if (code == null || code.isEmpty)
          AppAlert(severity: AlertSeverity.info, child: Text(context.t('kemlock.acct.twoStep.recoverySpent')))
        else ...[
          SheetText(context.t('kemlock.acct.twoStep.recoveryBody')),
          SecretSelection(
            child: SelectableText(
              code,
              key: const ValueKey('twostep-recovery-code'),
              style: AppType.mono(fontSize: 18, color: context.palette.text),
              contextMenuBuilder: secretTextMenu,
            ),
          ),
          AppAlert(severity: AlertSeverity.warning, child: Text(context.t('kemlock.acct.twoStep.recoveryWarning'))),
        ],
      ],
      [
        FilledButton(
          onPressed: () {
            _go(_Step.list);
            setState(() => _code = null);
          },
          child: Text(context.t('kemlock.acct.twoStep.recoveryDone')),
        ),
      ],
    );
  }
}
