/// Making a Kemlock Server account on the phone (`km_register.dart`), reached from the sync sheet's first step with the
/// server's address the person typed. The crypto is the web vault's and the browser extension's: the master key from the
/// password, OPAQUE's registration, a new root key wrapped under the password, the account's key pairs. The password goes
/// nowhere but into the key derivation.
///
/// The server decides who may register. With sign-ups closed, the sheet asks for the token of the invitation link; a server
/// that verifies new addresses holds the account back until its mailed link is opened, and the sheet offers to mail it again.
/// Afterwards the person is returned to the sign-in with the address filled in.
///
/// One network call each: `GET /config` (are sign-ups open) when the sheet opens, then the two registration requests, then,
/// when asked, a new confirmation mail. None of them carries the password.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../../../core/providers.dart';
import '../../../i18n/messages.dart';
import '../../../ui/ui.dart';
import '../kemlock/km_api.dart';
import '../kemlock/km_register.dart';
import '../kemlock_flow.dart';
import '../sync_sheet_frame.dart';
import '../sync_store.dart';
import 'account_credentials.dart' show looksLikeEmail, passwordProblem;
import 'account_support.dart';

class KemlockSignUp extends ConsumerStatefulWidget {
  const KemlockSignUp({super.key, required this.server, required this.email, required this.onBack, required this.onDone, this.pin});

  /// The server's address as typed.
  final String server;

  /// The certificate the person trusted for the server, when the system doesn't: the sign-up goes over it as the sign-in does.
  final String? pin;

  /// The address typed on the first step.
  final String email;

  /// Back to the first step.
  final VoidCallback onBack;

  /// Back to the sign-in, with the email of the account that was made.
  final ValueChanged<String> onDone;

  @override
  ConsumerState<KemlockSignUp> createState() => _KemlockSignUpState();
}

class _KemlockSignUpState extends ConsumerState<KemlockSignUp> {
  late final TextEditingController _email = TextEditingController(text: widget.email);
  final _name = TextEditingController();
  final _password = TextEditingController();
  final _again = TextEditingController();
  final _token = TextEditingController();

  var _busy = false;
  var _deriving = false;
  Object? _error;
  String? _notice;

  /// Whether sign-ups are open; null until the server said.
  bool? _open;

  /// Set once the account was made: whether the server holds it back for the mailed link.
  KmRegistered? _made;
  var _madeFor = '';

  @override
  void initState() {
    super.initState();
    for (final controller in [_email, _name, _password, _again, _token]) {
      controller.addListener(() => setState(() {}));
    }
    unawaited(_ask());
  }

  @override
  void dispose() {
    for (final controller in [_email, _name, _password, _again, _token]) {
      controller.dispose();
    }
    super.dispose();
  }

  /// Runs [action] with a client for the server, closed afterwards.
  Future<T?> _run<T>(Future<T> Function(KmApi api, Uri server) action) async {
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    final http.Client client = ref.read(kemlockClientFactoryProvider)(widget.pin);
    try {
      final server = kmServerUrl(widget.server);
      return await action(KmApi(client, clock: ref.read(clockProvider)), server);
    } catch (e) {
      if (mounted) setState(() => _error = e);
      return null;
    } finally {
      client.close();
      if (mounted) {
        setState(() {
          _busy = false;
          _deriving = false;
        });
      }
    }
  }

  Future<void> _ask() async {
    final open = await _run(kmSignupsOpen);
    if (open != null && mounted) setState(() => _open = open);
  }

  String get _passwordProblem => passwordProblem('', _password.text, _again.text) ?? '';

  bool get _ready => !_busy && looksLikeEmail(_email.text) && _passwordProblem.isEmpty && (_open != false || _token.text.trim().isNotEmpty);

  Future<void> _register() async {
    final parts = ref.read(kemlockSetupPartsProvider);
    final email = _email.text.trim();
    final made = await _run((api, server) async {
      setState(() => _deriving = true);
      return registerKmAccount(
        api: api,
        server: server,
        email: email,
        name: _name.text,
        password: _password.text,
        inviteToken: _token.text.trim().isEmpty ? null : _token.text.trim(),
        opaque: parts.opaque,
        argon2: parts.argon2,
      );
    });
    if (made != null && mounted) {
      setState(() {
        _made = made;
        _madeFor = email;
        _password.clear();
        _again.clear();
      });
    }
  }

  Future<void> _resend() async {
    final ok = await _run((api, server) => resendKmConfirmation(api, server, _madeFor).then((_) => true));
    if (ok == true && mounted) setState(() => _notice = context.t('kemlock.acct.register.resent'));
  }

  Widget? get _alert {
    if (_error case final problem?) return AppAlert(severity: AlertSeverity.error, child: Text(accountProblemText(context, problem)));
    if (_notice case final text?) return AppAlert(severity: AlertSeverity.info, child: Text(text));
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final made = _made;
    if (made != null) return _doneView(context, made);
    final problem = _password.text.isEmpty && _again.text.isEmpty ? null : _passwordProblem;
    return PopScope(
      canPop: !_busy,
      child: SyncSheetFrame(
        icon: const Icon(Icons.person_add_alt_1_outlined),
        title: context.t('kemlock.acct.register.title'),
        leading: TextButton(
          key: const ValueKey('signup-back'),
          style: inheritButtonStyle(context),
          onPressed: _busy ? null : widget.onBack,
          child: Text(context.t('kemlock.back')),
        ),
        actions: [
          FilledButton(
            key: const ValueKey('signup-create'),
            onPressed: _ready ? _register : null,
            child: Text(context.t('kemlock.acct.register.create')),
          ),
        ],
        children: [
          SheetText(context.t('kemlock.acct.register.body', {'host': kmHost(widget.server)})),
          ?_alert,
          if (_open == false) AppAlert(severity: AlertSeverity.info, child: Text(context.t('kemlock.acct.register.closed'))),
          if (_open == false)
            accountField(
              context,
              controller: _token,
              label: context.t('kemlock.acct.register.invite'),
              enabled: !_busy,
              fieldKey: const ValueKey('signup-invite'),
            ),
          accountField(
            context,
            controller: _email,
            label: context.t('kemlock.field.email'),
            enabled: !_busy,
            keyboard: TextInputType.emailAddress,
            fieldKey: const ValueKey('signup-email'),
          ),
          accountField(
            context,
            controller: _name,
            label: context.t('kemlock.acct.register.name'),
            enabled: !_busy,
            fieldKey: const ValueKey('signup-name'),
          ),
          accountField(
            context,
            controller: _password,
            label: context.t('kemlock.field.password'),
            enabled: !_busy,
            obscure: true,
            helper: context.t('kemlock.acct.register.passwordHelper', {'min': kmMasterPasswordMin}),
            fieldKey: const ValueKey('signup-password'),
          ),
          accountField(
            context,
            controller: _again,
            label: context.t('kemlock.acct.password.again'),
            enabled: !_busy,
            obscure: true,
            fieldKey: const ValueKey('signup-again'),
          ),
          if (problem != null && problem.isNotEmpty)
            Text(
              context.t('kemlock.acct.password.problem.$problem', {'min': kmMasterPasswordMin}),
              key: const ValueKey('signup-problem'),
              style: AppType.caption.copyWith(color: context.palette.error),
            ),
          SheetText(context.t('kemlock.acct.register.noRecovery')),
          if (_busy)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                const LinearProgressIndicator(),
                if (_deriving) Text(context.t('kemlock.deriving'), style: AppType.caption.copyWith(color: context.palette.textSecondary)),
              ],
            ),
        ],
      ),
    );
  }

  Widget _doneView(BuildContext context, KmRegistered made) => PopScope(
    canPop: !_busy,
    child: SyncSheetFrame(
      icon: const Icon(Icons.mark_email_read_outlined),
      title: context.t('kemlock.acct.register.doneTitle'),
      actions: [
        FilledButton(
          key: const ValueKey('signup-continue'),
          onPressed: _busy ? null : () => widget.onDone(_madeFor),
          child: Text(context.t('kemlock.acct.register.toSignIn')),
        ),
      ],
      children: [
        AppAlert(
          severity: AlertSeverity.success,
          child: Text(
            context.t(made.confirmationRequired ? 'kemlock.acct.register.confirmMail' : 'kemlock.acct.register.ready', {'email': _madeFor}),
          ),
        ),
        ?_alert,
        if (made.confirmationRequired)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: const ValueKey('signup-resend'),
              onPressed: _busy ? null : _resend,
              child: Text(context.t('kemlock.acct.register.resend')),
            ),
          ),
        if (_busy) const LinearProgressIndicator(),
      ],
    ),
  );
}
