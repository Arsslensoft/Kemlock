import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/breaches/breach_providers.dart';
import '../features/settings/prefs.dart';
import '../platform/autofill.dart';
import '../vault/vault_controller.dart';

/// Hands the phone the domains of the sites the breach list says took passwords, so the Android
/// fill screen can warn before filling into one of them. The list is public data and the same for every
/// vault, so it is handed over in the clear, once per list, while the open vault has something filled by
/// the phone; the phone keeps it beside the autofill files and nothing else reads it. It asks
/// the network for nothing: it is the list the app already has (bundled, or the online refresh the
/// person turned on).
class BreachedSitesHost extends ConsumerStatefulWidget {
  const BreachedSitesHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<BreachedSitesHost> createState() => _BreachedSitesHostState();
}

class _BreachedSitesHostState extends ConsumerState<BreachedSitesHost> {
  /// What was last handed to the phone, so an unchanged list isn't written again.
  int? _last;

  @override
  void initState() {
    super.initState();
    ref.listenManual(breachListProvider, (_, _) => _write(), fireImmediately: true);
    ref.listenManual(vaultControllerProvider.select((state) => state.isUnlocked), (_, _) => _write());
    ref.listenManual(prefsProvider.select(_fills), (_, _) => _write());
  }

  static bool _fills(Prefs prefs) => prefs.autofill || prefs.passkeys || prefs.passwords || prefs.autofillCards || prefs.autofillIdentities;

  Future<void> _write() async {
    // Only the Android fill screen reads the list: iOS has no such screen, so nothing is written there
    if (defaultTargetPlatform == TargetPlatform.iOS) return;
    if (!mounted || !ref.read(vaultControllerProvider).isUnlocked || !_fills(ref.read(prefsProvider))) return;
    final list = ref.read(breachListProvider).value;
    if (list == null) return;
    // The breaches that took passwords; the others don't make a login form dangerous
    final domains = {
      for (final breach in list.entries)
        if (breach.passwords) breach.domain.toLowerCase(),
    }.toList()..sort();
    final digest = Object.hashAll(domains);
    if (_last == digest) return;
    _last = digest;
    try {
      await ref.read(autofillPlatformProvider).writeBreachedSites(domains);
    } catch (_) {
      // Handed over again on the next change or unlock
      _last = null;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
