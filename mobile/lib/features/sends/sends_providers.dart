import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../core/providers.dart';
import '../../platform/network.dart';
import '../sync/sync_store.dart';
import 'sends_recipient.dart';
import 'sends_service.dart';

/// Opens Sends from links, over the app's gated client with no pin (`kemlockClientFactoryProvider`): offline mode
/// refuses it. It needs no account. Tests override it with a fake server's client.
final sendsRecipientProvider = Provider<SendsRecipient>((ref) => SendsRecipient(clientFor: ref.watch(kemlockClientFactoryProvider)));

/// Makes the client for a Send whose server shows a certificate the person has just compared and trusted. The
/// certificate is held by the sheet that opens the Send, for as long as it is open, and is never kept by the phone.
final sendPinnedClientProvider = Provider<http.Client Function(String? pin)>(
  (ref) => gatedClientFactory(ref.watch(networkGateProvider), ref.watch(plainPinnedClientFactoryProvider)),
);

/// The owner's Sends of the vault's Klavidor Server account, or null when there is none to ask: no Klavidor Server sync,
/// or the sync's host isn't running (the vault is locked, or offline mode has stopped sync).
final sendsServiceProvider = Provider<SendsService?>((ref) {
  final host = ref.watch(kemlockHostProvider);
  final target = ref.watch(syncProvider.select((state) => state.settings?.kemlock));
  if (host == null || target == null) return null;
  return SendsService(host: host, target: target, clock: ref.watch(clockProvider));
});
