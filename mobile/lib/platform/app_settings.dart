import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens the phone's settings for this app, where a permission refused for good is given back.
abstract interface class AppSettings {
  /// False when nothing could show them.
  Future<bool> open();
}

/// [AppSettings] on the phone: iOS has an address for them, Android a channel of `MainActivity`.
class PlatformAppSettings implements AppSettings {
  const PlatformAppSettings();

  static const _channel = MethodChannel('kemlock/app_settings');

  @override
  Future<bool> open() async {
    try {
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        return await launchUrl(Uri.parse('app-settings:'), mode: LaunchMode.externalApplication);
      }
      return await _channel.invokeMethod<bool>('open') ?? false;
    } catch (_) {
      return false;
    }
  }
}

final appSettingsProvider = Provider<AppSettings>((ref) => const PlatformAppSettings());
