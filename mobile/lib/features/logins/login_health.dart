// Which logins put the person at risk, as the Vault tab's tags and the login sheet say it: the findings of the security reports
// (docs/security-reports.md, `features/security/security_report.dart`) laid over the logins they name. The hub lists the same
// findings by report.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/features/reports/report_types.dart';

import '../security/security_report.dart';

/// What can be wrong with a login.
enum LoginWarning {
  /// The password is in known data breaches (`exposed`).
  breached,

  /// The site was breached after the password was set (`compromisedSite`).
  siteBreached,

  /// The password is on other logins too (`reused`).
  reused,

  /// The password is quick to guess (`weak`).
  weak,

  /// An address is `http://` (`unsecured`).
  unsecured,

  /// The site offers two-step codes and none is linked (`noTwoStep`).
  noCode,
}

const _warningOfKind = {
  FindingKind.exposed: LoginWarning.breached,
  FindingKind.compromisedSite: LoginWarning.siteBreached,
  FindingKind.reused: LoginWarning.reused,
  FindingKind.weak: LoginWarning.weak,
  FindingKind.unsecured: LoginWarning.unsecured,
  FindingKind.noTwoStep: LoginWarning.noCode,
};

/// The warnings of a vault's logins.
class LoginHealth {
  const LoginHealth(this._warnings, this._sharing);

  static const empty = LoginHealth({}, {});

  /// The warnings in [result], dismissed findings left out: they are not in the result.
  factory LoginHealth.of(ReportResult result) {
    final warnings = <String, Set<LoginWarning>>{};
    final sharing = <String, List<String>>{};
    for (final finding in result.findings) {
      final warning = _warningOfKind[finding.kind];
      if (warning == null) continue;
      for (final id in finding.itemIds) {
        (warnings[id] ??= {}).add(warning);
        if (warning == LoginWarning.reused) {
          sharing[id] = [
            for (final other in finding.itemIds)
              if (other != id) other,
          ];
        }
      }
    }
    return LoginHealth(warnings, sharing);
  }

  final Map<String, Set<LoginWarning>> _warnings;
  final Map<String, List<String>> _sharing;

  /// The warnings of the login [id].
  Set<LoginWarning> of(String id) => _warnings[id] ?? const {};

  /// The other logins whose password is the login [id]'s.
  List<String> reusedWith(String id) => _sharing[id] ?? const [];

  /// How many logins have [warning].
  int count(LoginWarning warning) => _warnings.values.where((warnings) => warnings.contains(warning)).length;

  /// The ids of the logins with [warning], in the vault's order.
  List<String> idsWith(LoginWarning warning) => [
    for (final MapEntry(:key, :value) in _warnings.entries)
      if (value.contains(warning)) key,
  ];

  bool get isEmpty => _warnings.values.every((warnings) => warnings.isEmpty);
}

/// The open vault's login health, from the report once the data it reads is loaded.
final loginHealthProvider = Provider<LoginHealth>((ref) {
  final result = ref.watch(securityReportProvider);
  return result == null ? LoginHealth.empty : LoginHealth.of(result);
});
