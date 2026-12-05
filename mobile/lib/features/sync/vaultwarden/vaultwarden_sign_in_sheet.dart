/// Signing in again to the Vaultwarden account of a move, when the session the move kept is gone (a password change,
/// a removed device, or no session at all). The server and the email are the home's, which the move already knows; the
/// master password opens the account's key once and is never kept. An account with a second step asks for its code: an
/// authenticator code, an emailed code or a YubiKey code. The signed-in session is stored for the move to read with, and
/// nothing is written to the Vaultwarden server.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ids.dart';
import '../../../core/providers.dart';
import '../../../i18n/messages.dart';
import '../../../ui/ui.dart';
import '../../../vault/vault_controller.dart';
import '../../../vault/vault_providers.dart';
import '../kemlock_move.dart';
import '../sync.dart';
import '../sync_messages.dart';
import '../sync_sheet_frame.dart';
import '../sync_store.dart';
import 'vw_access.dart';
import 'vw_api.dart';
import 'vw_models.dart';
import 'vw_sign_in.dart';

/// How the master password becomes keys. Widget tests override it with a cheap one, as their fake time can't wait for
/// an isolate.
final vwKeyDerivationProvider = Provider<VwKeyDerivation>((ref) => const VwKeyDerivation());

/// Whether [error], what a move stopped with, is the Vaultwarden session being gone: signing in again fixes it.
bool needsVaultwardenSignIn(Object error) => error is VwError && error.problem == VwProblem.signedOut;

/// Opens the sign-in sheet for the vault's Vaultwarden home; true once a session was stored.
Future<bool?> showVaultwardenSignIn(BuildContext context) => showAppBottomSheet<bool>(
  context,
  label: context.t('kemlock.move.vw.title'),
  builder: (context) => const VaultwardenSignInSheet(),
);

/// "Sign in again": opens the sheet, and goes on with the move when it signed in.
class VaultwardenSignInButton extends ConsumerWidget {
  const VaultwardenSignInButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => FilledButton.tonal(
    onPressed: () async {
      final signedIn = await showVaultwardenSignIn(context);
      if (signedIn ?? false) unawaited(ref.read(kemlockMoveProvider.notifier).resume());
    },
    child: Text(context.t('kemlock.move.vw.signInAgain')),
  );
}

/// The words for what went wrong talking to Vaultwarden.
String _problemText(BuildContext context, Object error) => switch (error) {
  VwError(:final problem) => switch (problem) {
    VwProblem.insecure => context.t('sync.problem.insecure'),
    VwProblem.address => context.t('sync.problem.address'),
    VwProblem.auth => context.t('kemlock.move.vw.problem.auth'),
    VwProblem.code => context.t('kemlock.move.vw.problem.code'),
    VwProblem.signedOut => context.t('sync.problem.signedOut'),
    VwProblem.network => context.t('kemlock.move.vw.problem.network'),
    VwProblem.unsupported => context.t('sync.problem.unsupported'),
    VwProblem.server => context.t('kemlock.move.vw.problem.server'),
  },
  _ => problemText(context, problemOf(error)),
};

String _providerLabel(BuildContext context, int provider) => context.t(switch (provider) {
  VwTwoFactor.email => 'kemlock.move.vw.step.email',
  VwTwoFactor.yubikey => 'kemlock.move.vw.step.yubikey',
  _ => 'kemlock.move.vw.step.authenticator',
});

class VaultwardenSignInSheet extends ConsumerStatefulWidget {
  const VaultwardenSignInSheet({super.key});

  @override
  ConsumerState<VaultwardenSignInSheet> createState() => _VaultwardenSignInSheetState();
}

class _VaultwardenSignInSheetState extends ConsumerState<VaultwardenSignInSheet> {
  final _password = TextEditingController();
  final _code = TextEditingController();
  var _busy = false;
  var _deriving = false;
  Object? _error;

  VwSignIn? _signIn;
  VwSignInNeedsStep? _needs;
  int? _provider;
  var _remember = true;
  var _emailSent = false;
  String? _deviceId;
  String? _rememberToken;

  VaultwardenTarget? get _target => ref.read(syncProvider).settings?.vaultwarden;

  @override
  void initState() {
    super.initState();
    for (final controller in [_password, _code]) {
      controller.addListener(() => setState(() {}));
    }
    unawaited(_loadDevice());
  }

  @override
  void dispose() {
    _password.dispose();
    _code.dispose();
    super.dispose();
  }

  VaultwardenAccess _access() => VaultwardenAccess(
    vault: ref.read(vaultStoreProvider),
    session: ref.read(vaultControllerProvider).session!,
    clientFor: ref.read(pinnedClientFactoryProvider),
    info: ref.read(vwClientInfoProvider),
    clock: ref.read(clockProvider),
  );

  /// The vault's device id and remember token, kept from the session before.
  Future<void> _loadDevice() async {
    final access = _access();
    try {
      final stored = await access.loadCredentials();
      if (!mounted) return;
      _deviceId = stored?.deviceId;
      _rememberToken = stored?.rememberToken;
    } finally {
      access.dispose();
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _deriving = false;
        });
      }
    }
  }

  Future<void> _submit() => _run(() async {
    final target = _target;
    if (target == null) return;
    final signIn = _signIn ??= VwSignIn(
      VwApi(ref.read(pinnedClientFactoryProvider)(target.pin), clock: ref.read(clockProvider), info: ref.read(vwClientInfoProvider)),
      clock: ref.read(clockProvider),
      derive: ref.read(vwKeyDerivationProvider),
    );
    if (!_connected) {
      await signIn.connect(target.server, target.email);
      _connected = true;
    }
    await _signInWith(signIn);
  });

  var _connected = false;

  Future<void> _signInWith(VwSignIn signIn, {VwSecondStep? step}) async {
    setState(() => _deriving = true);
    final result = await signIn.signIn(_password.text, deviceId: _deviceId ??= newUuid(), step: step, rememberToken: _rememberToken);
    if (!mounted) return;
    switch (result) {
      case VwSignInNeedsStep():
        setState(() {
          _needs = result;
          _provider = result.supported.firstOrNull;
          _code.clear();
        });
      case VwSignInDone(:final credentials):
        final access = _access();
        try {
          await access.saveCredentials(credentials);
        } finally {
          access.dispose();
        }
        if (mounted) Navigator.of(context).pop(true);
    }
  }

  Future<void> _sendEmail() => _run(() async {
    await _signIn!.sendEmailCode();
    if (mounted) setState(() => _emailSent = true);
  });

  Future<void> _secondStep() => _run(() async {
    final provider = _provider;
    if (provider == null) return;
    await _signInWith(_signIn!, step: VwSecondStep(provider: provider, code: _code.text, remember: _remember));
  });

  @override
  Widget build(BuildContext context) {
    final target = _target;
    final needs = _needs;
    final p = context.palette;
    final asking = needs != null;
    final canSubmit = !_busy && _password.text.isNotEmpty && target != null;
    final canSend = !_busy && _code.text.trim().isNotEmpty && _provider != null;
    return PopScope(
      canPop: !_busy,
      child: SyncSheetFrame(
        icon: const Icon(Icons.drive_file_move_outline),
        title: context.t('kemlock.move.vw.title'),
        actions: [
          TextButton(
            style: inheritButtonStyle(context),
            onPressed: _busy ? null : () => Navigator.of(context).pop(false),
            child: Text(context.t('changePw.cancel')),
          ),
          FilledButton(
            onPressed: asking ? (canSend ? _secondStep : null) : (canSubmit ? _submit : null),
            child: Text(context.t('kemlock.move.vw.signIn')),
          ),
        ],
        children: [
          if (target != null) SheetText(context.t('kemlock.move.vw.body', {'host': vwHost(target.server), 'email': target.email})),
          if (_error case final error?) AppAlert(severity: AlertSeverity.error, child: Text(_problemText(context, error))),
          if (!asking)
            TextField(
              enableIMEPersonalizedLearning: false,
              controller: _password,
              enabled: !_busy,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              autofillHints: const [AutofillHints.password],
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => canSubmit ? _submit() : null,
              decoration: InputDecoration(
                labelText: context.t('kemlock.move.vw.password'),
                helperText: context.t('kemlock.move.vw.passwordHelper'),
                helperMaxLines: 3,
              ),
            )
          else ...[
            Text(context.t('kemlock.move.vw.step.title'), style: AppType.h6),
            if (needs.supported.isEmpty)
              AppAlert(severity: AlertSeverity.info, child: Text(context.t('kemlock.move.vw.step.unsupported')))
            else ...[
              if (needs.supported.length > 1)
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final provider in needs.supported)
                      ChoiceChip(
                        label: Text(_providerLabel(context, provider)),
                        selected: provider == _provider,
                        onSelected: _busy ? null : (_) => setState(() => _provider = provider),
                      ),
                  ],
                ),
              if (_provider == VwTwoFactor.email)
                Row(
                  children: [
                    Expanded(
                      child: SheetText(
                        _emailSent
                            ? context.t('kemlock.move.vw.step.emailSent', {'email': needs.emailHint ?? ''})
                            : context.t('kemlock.move.vw.step.emailNotSent'),
                      ),
                    ),
                    TextButton(onPressed: _busy ? null : _sendEmail, child: Text(context.t('kemlock.move.vw.step.send'))),
                  ],
                ),
              TextField(
                enableIMEPersonalizedLearning: false,
                controller: _code,
                enabled: !_busy,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: _provider == VwTwoFactor.yubikey ? TextInputType.text : TextInputType.number,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => canSend ? _secondStep() : null,
                decoration: InputDecoration(
                  labelText: context.t('kemlock.move.vw.step.code'),
                  helperText: _provider == VwTwoFactor.yubikey ? context.t('kemlock.move.vw.step.yubikeyHelper') : null,
                ),
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                value: _remember,
                onChanged: _busy ? null : (on) => setState(() => _remember = on),
                title: Text(context.t('kemlock.move.vw.step.remember')),
              ),
            ],
          ],
          if (_busy)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                const LinearProgressIndicator(),
                if (_deriving) Text(context.t('kemlock.deriving'), style: AppType.caption.copyWith(color: p.textSecondary)),
              ],
            ),
        ],
      ),
    );
  }
}
