import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../i18n/messages.dart';
import '../platform/screen_capture.dart';
import '../ui/ui.dart';

/// Covers the whole app while the screen is recorded or mirrored (iOS), so a recording shows the
/// ground colour and a short note instead of codes, logins and secrets. The app stays under the
/// cover, unchanged, and comes back when the recording stops. This is not a block on screenshots,
/// which iOS lets no app prevent (see [ScreenCapture]).
class CaptureShield extends ConsumerWidget {
  const CaptureShield({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final captured = ref.watch(screenCapturedProvider).value ?? false;
    if (!captured) return child;
    final p = context.palette;
    return Stack(
      textDirection: TextDirection.ltr,
      children: [
        // Under the cover and out of reach of taps and of the screen reader, so nothing is read aloud either
        ExcludeSemantics(child: IgnorePointer(child: child)),
        Positioned.fill(
          child: ColoredBox(
            key: const ValueKey('capture-shield'),
            color: p.background,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 12,
                  children: [
                    Icon(Icons.screen_lock_portrait_rounded, size: 40, color: p.textSecondary),
                    Text(
                      context.t('capture.hidden.title'),
                      textAlign: TextAlign.center,
                      style: AppType.h5.copyWith(color: p.text, decoration: TextDecoration.none),
                    ),
                    Text(
                      context.t('capture.hidden.body'),
                      textAlign: TextAlign.center,
                      style: AppType.body2.copyWith(color: p.textSecondary, decoration: TextDecoration.none),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
