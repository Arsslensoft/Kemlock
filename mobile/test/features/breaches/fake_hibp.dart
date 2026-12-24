import 'dart:convert';

import 'package:flutter_riverpod/misc.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kemlock/features/breaches/hibp.dart';
import 'package:kemlock_core/features/reports/report_types.dart' show SiteInfo;

import '../../helpers/test_app.dart' show testReportLists;

/// Stands in for Have I Been Pwned's breach API and for 2FA Directory's two lists: answers with [breaches], the last of
/// them as the latest, and with the bundled two-step and passkey lists as they are, and keeps what it was asked.
class FakeHibp {
  FakeHibp(this.breaches);

  List<Object?> breaches;
  int status = 200;

  /// Sent as the whole list instead of [breaches], when set.
  String? body;
  bool offline = false;
  final requests = <http.Request>[];

  /// The paths asked of Have I Been Pwned, in order.
  List<String> get asked => [
    for (final request in requests)
      if (request.url.host == 'haveibeenpwned.com') request.url.path,
  ];

  /// The hosts every request went to, in order.
  List<String> get hosts => [for (final request in requests) request.url.host];

  late final client = MockClient((request) async {
    requests.add(request);
    if (offline) throw http.ClientException('offline', request.url);
    if (status != 200) return http.Response('error', status);
    return switch (request.url.host + request.url.path) {
      'haveibeenpwned.com/api/v3/latestbreach' => http.Response.bytes(utf8.encode(jsonEncode(breaches.last)), 200),
      'haveibeenpwned.com/api/v3/breaches' => http.Response.bytes(utf8.encode(body ?? jsonEncode(breaches)), 200),
      'api.2fa.directory/v4/totp.json' => _sites(testReportLists.twoFactor.sites),
      'passkeys-api.2fa.directory/v1/supported.json' => _sites(testReportLists.passkeys.sites),
      _ => http.Response('not found', 404),
    };
  });

  static http.Response _sites(Map<String, SiteInfo> sites) => http.Response.bytes(
    utf8.encode(
      jsonEncode([
        for (final MapEntry(:key, :value) in sites.entries) [key, value.toJson()],
      ]),
    ),
    200,
  );

  /// This service in place of the real one, and a user agent that needs no plugin.
  List<Override> get overrides => [
    hibpClientProvider.overrideWithValue(client),
    hibpUserAgentProvider.overrideWith((ref) async => 'Klavidor/1.1.0'),
  ];
}
