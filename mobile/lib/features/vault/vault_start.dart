import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import '../autofill/autofill_sheet.dart';
import '../import/import_sheet.dart';
import '../logins/login_edit_sheet.dart';
import '../pgp/pgp_actions.dart';
import '../settings/prefs.dart';
import '../settings/vault_health_card.dart' show ScoreRing;

/// The line beside the ring, by how many of the three steps are done.
const _headlines = ['vault.start.none', 'vault.start.one', 'vault.start.two', 'vault.start.all'];

/// What a vault with no login starts with: a ring of the steps done, and the three steps that make a password manager
/// useful, each opening a screen the app already has. A step is ticked from what the vault and the phone say, never because
/// it was tapped. With [whole], for a vault that holds nothing at all, the way to move 2FA codes in (while there is none)
/// and the PGP actions, which need no key, follow.
class VaultStart extends ConsumerStatefulWidget {
  const VaultStart({super.key, this.whole = false});

  final bool whole;

  @override
  ConsumerState<VaultStart> createState() => _VaultStartState();
}

class _VaultStartState extends ConsumerState<VaultStart> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    // Back from the phone's settings, where autofill may have been turned on or off
    _lifecycle = AppLifecycleListener(onResume: () => ref.invalidate(autofillStatusProvider));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final b = context.bmc;
    final (hasLogin, hasCodes, hidden) = ref.watch(
      vaultControllerProvider.select((state) => (state.logins.isNotEmpty, state.accounts.isNotEmpty, state.vault.hidden)),
    );
    final fillsPasswords = ref.watch(prefsProvider.select((prefs) => prefs.passwords));
    // On when the phone fills from Kemlock and this vault's logins are among what it fills
    final autofill = !hidden && fillsPasswords && (ref.watch(autofillStatusProvider).value?.enabled ?? false);
    final steps = [
      (
        key: 'start-import',
        icon: Icons.download_rounded,
        title: 'vault.start.import',
        detail: 'vault.start.import.detail',
        done: hasLogin,
        open: () => showImportSheet(context),
      ),
      (
        key: 'start-autofill',
        icon: Icons.task_alt_rounded,
        title: 'vault.start.autofill',
        detail: 'vault.start.autofill.detail',
        done: autofill,
        open: () => showAutofillSheet(context),
      ),
      (
        key: 'start-login',
        icon: Icons.password_rounded,
        title: 'vault.start.login',
        detail: 'vault.start.login.detail',
        done: hasLogin,
        open: () => showLoginEditSheet(context),
      ),
    ];
    final done = steps.where((step) => step.done).length;
    // The step to do next carries the accent
    final next = steps.indexWhere((step) => !step.done);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Rise(
          duration: const Duration(milliseconds: 550),
          delay: const Duration(milliseconds: 50),
          child: Container(
            margin: const EdgeInsets.only(top: 22),
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: p.paper,
              border: Border.all(color: p.divider),
              borderRadius: BorderRadius.circular(22),
            ),
            child: Semantics(
              container: true,
              child: Row(
                children: [
                  ScoreRing(score: done, total: steps.length, color: b.accentText),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.t(_headlines[done]),
                          style: AppType.body1.copyWith(
                            fontSize: 19,
                            fontWeight: FontWeight.w600,
                            letterSpacing: -0.285,
                            height: 1.4,
                            color: p.text,
                          ),
                        ),
                        Text(context.t('vault.start.encrypted'), style: AppType.body2.copyWith(color: p.textSecondary)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Rise(
          delay: const Duration(milliseconds: 90),
          child: Group(
            key: const ValueKey('start-steps'),
            children: [
              for (final (i, step) in steps.indexed)
                GroupRow(
                  key: ValueKey(step.key),
                  first: i == 0,
                  icon: Icon(step.icon),
                  primary: context.t(step.title),
                  secondary: context.t(step.detail),
                  accent: i == next,
                  muted: step.done,
                  tag: step.done ? const _Done() : null,
                  onTap: () => unawaited(step.open()),
                ),
            ],
          ),
        ),
        if (widget.whole) ...[
          if (!hasCodes) ...[
            SectionLabel(context.t('vault.start.also')),
            Rise(
              delay: const Duration(milliseconds: 180),
              child: Group(
                key: const ValueKey('start-codes'),
                children: [
                  GroupRow(
                    first: true,
                    icon: const Icon(Icons.timer_outlined),
                    primary: context.t('vault.start.codes'),
                    secondary: context.t('vault.start.codes.detail'),
                    onTap: () => context.go('/accounts'),
                  ),
                ],
              ),
            ),
          ],
          // Encrypting with a passphrase needs no key, so an empty vault has the four actions too
          const PgpActionsRow(),
        ],
      ],
    );
  }
}

/// The check that pops into a step's row once it is done.
class _Done extends StatelessWidget {
  const _Done();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      label: context.t('vault.start.done'),
      child: PopIn(
        child: Container(
          width: 26,
          height: 26,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: p.primary, shape: BoxShape.circle),
          child: Icon(Icons.check_rounded, size: 17, color: p.onPrimary),
        ),
      ),
    );
  }
}
