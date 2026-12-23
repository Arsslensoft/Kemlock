import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';

/// Closes a guarded form once its work is saved, with whatever was opened over it meanwhile, such as the question about
/// unsaved input: a plain pop would close that alone and leave the filled form, to be saved a second time.
void closeSaved(BuildContext context) {
  final route = ModalRoute.of(context);
  final navigator = Navigator.of(context);
  // A form in the detail pane has no route of its own, only the page's, which holds nothing above it to close
  if (route is PopupRoute) navigator.popUntil((other) => identical(other, route));
  navigator.pop();
}

/// Asks before a form holding [changed] input closes by Back, a tap outside it or `Navigator.maybePop`, and stays while it is
/// [busy] saving. Its sheet is opened with `enableDrag: false`, since a drag closes a sheet without asking.
class UnsavedGuard extends StatelessWidget {
  const UnsavedGuard({super.key, required this.changed, this.busy, required this.child});

  final bool Function() changed;
  final bool Function()? busy;
  final Widget child;

  Future<void> _leave(BuildContext context) async {
    if (busy?.call() ?? false) return;
    final route = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    if (changed()) {
      final discard = await showConfirmDialog(
        context,
        title: context.t('app.unsaved.title'),
        body: Text(context.t('app.unsaved.body')),
        confirmLabel: context.t('app.unsaved.discard'),
        cancelLabel: context.t('app.unsaved.keep'),
      );
      if (!discard) return;
    }
    // Only the form's own route: something else may have closed it, or opened over it, meanwhile
    if (context.mounted && (route?.isCurrent ?? false)) navigator.pop();
  }

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _leave(context);
    },
    child: child,
  );
}
