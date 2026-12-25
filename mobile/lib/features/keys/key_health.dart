// Key health on the Vault tab's Keys filter: a row counting weak or
// non-post-quantum keys and contacts while any has a warning, and the sheet
// it opens, grouped by severity.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../crypto/keys/keys.dart' as crypto;
import '../../i18n/messages.dart';
import '../../models/contact.dart';
import '../../models/vault_key.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import '../contacts/contact_sheet.dart';
import 'key_bridge.dart';
import 'key_sheet.dart';

/// One flagged key or contact in [KeyHealth].
class FlaggedKeyEntry {
  const FlaggedKeyEntry({required this.id, required this.name, required this.isContact, required this.warnings, this.key, this.contact});

  final String id;
  final String name;
  final bool isContact;
  final List<crypto.CryptoWarning> warnings;
  final VaultKey? key;
  final Contact? contact;

  bool get isWeak => warnings.any((w) => w.isWeak);
}

/// Cryptographic health of the vault's keys and contacts.
class KeyHealth {
  const KeyHealth({required this.weak, required this.notPostQuantum});

  final List<FlaggedKeyEntry> weak;
  final List<FlaggedKeyEntry> notPostQuantum;

  bool get isEmpty => weak.isEmpty && notPostQuantum.isEmpty;
}

final keyHealthProvider = Provider<KeyHealth>((ref) {
  final keys = ref.watch(vaultControllerProvider.select((state) => state.keys));
  final contacts = ref.watch(vaultControllerProvider.select((state) => state.contacts));
  final now = ref.watch(clockProvider)();
  final weak = <FlaggedKeyEntry>[];
  final notPostQuantum = <FlaggedKeyEntry>[];

  for (final key in keys) {
    final warnings = keyWarningsOf(key, now: now);
    if (warnings.isEmpty) continue;
    final entry = FlaggedKeyEntry(id: key.id, name: key.name, isContact: false, warnings: warnings, key: key);
    (entry.isWeak ? weak : notPostQuantum).add(entry);
  }
  for (final contact in contacts) {
    final warnings = contactWarningsOf(contact, now: now);
    if (warnings.isEmpty) continue;
    final entry = FlaggedKeyEntry(id: contact.id, name: contact.name, isContact: true, warnings: warnings, contact: contact);
    (entry.isWeak ? weak : notPostQuantum).add(entry);
  }
  return KeyHealth(weak: weak, notPostQuantum: notPostQuantum);
});

/// "1 weak · 2 not post-quantum": each severity some key or contact has, counted.
String keyHealthSummary(BuildContext context, KeyHealth health) => [
  if (health.weak.isNotEmpty) context.t('keys.health.count.weak', {'count': '${health.weak.length}'}),
  if (health.notPostQuantum.isNotEmpty) context.t('keys.health.count.notPostQuantum', {'count': '${health.notPostQuantum.length}'}),
].join(' · ');

/// The Key health row on the Vault tab's Keys filter, while any key or
/// contact has a cryptographic warning.
class KeyHealthRow extends ConsumerWidget {
  const KeyHealthRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final health = ref.watch(keyHealthProvider);
    if (health.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Group(
        key: const ValueKey('key-health'),
        children: [
          GroupRow(
            first: true,
            icon: const Icon(Icons.shield_outlined),
            primary: context.t('keys.health.title'),
            secondary: keyHealthSummary(context, health),
            onTap: () => unawaited(showKeyHealthSheet(context)),
          ),
        ],
      ),
    );
  }
}

/// Opens the keys and contacts grouped by cryptographic warning.
Future<void> showKeyHealthSheet(BuildContext context) =>
    showAppBottomSheet<void>(context, label: context.t('keys.health.title'), builder: (_) => const KeyHealthSheet());

class KeyHealthSheet extends ConsumerWidget {
  const KeyHealthSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final b = context.bmc;
    final health = ref.watch(keyHealthProvider);

    Widget section(String labelId, String tag, List<FlaggedKeyEntry> entries, {String? noteId}) {
      if (entries.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionLabel(context.t(labelId)),
          if (noteId != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
              child: Text(context.t(noteId), style: AppType.caption.copyWith(color: context.palette.textSecondary)),
            ),
          Group(
            children: [
              for (final (i, entry) in entries.indexed)
                GroupRow(
                  key: ValueKey('key-health:$tag:${entry.id}'),
                  first: i == 0,
                  primary: entry.name,
                  secondary: [
                    for (final w in entry.warnings) context.t(cryptoWarningMessageId(w.kind), {'detail': w.detail ?? ''}),
                  ].first,
                  onTap: () => unawaited(_open(context, entry)),
                ),
            ],
          ),
        ],
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DialogHeading(icon: const Icon(Icons.shield_outlined), title: context.t('keys.health.title')),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                if (health.isEmpty)
                  Text(context.t('keys.health.none'), style: AppType.body1.copyWith(color: context.palette.textSecondary)),
                section('keys.health.section.weak', 'weak', health.weak),
                section(
                  'keys.health.section.notPostQuantum',
                  'not-pq',
                  health.notPostQuantum,
                  noteId: 'keys.health.section.notPostQuantum.note',
                ),
                Text(context.t('keys.health.note'), style: AppType.caption.copyWith(color: b.faint)),
              ],
            ),
          ),
        ),
      ],
    );
  }

  static Future<void> _open(BuildContext context, FlaggedKeyEntry entry) =>
      entry.isContact ? showContactSheet(context, entry.contact!) : showKeySheet(context, entry.key!);
}
