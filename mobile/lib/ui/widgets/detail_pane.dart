import 'package:flutter/material.dart';

/// The width from which the app lays itself out for a tablet or a desktop window: a navigation rail in place of the floating
/// tab bar, and, on the Vault and Codes tabs, the list beside the detail of the item chosen.
const wideBreakpoint = 840.0;

/// Whether the window is wide enough for the wide layout. A phone, and a tablet held upright, are not.
bool isWideWidth(double width) => width >= wideBreakpoint;

/// Marks a subtree laid out inside the wide layout, where the page is not under a floating tab bar. The width a page reads from its
/// [MediaQuery] is then the width of the pane it sits in.
class WideLayout extends InheritedWidget {
  const WideLayout({super.key, required super.child});

  /// Whether [context] is inside the wide layout.
  static bool of(BuildContext context) => context.getInheritedWidgetOfExactType<WideLayout>() != null;

  @override
  bool updateShouldNotify(WideLayout oldWidget) => false;
}

/// The detail pane of the wide layout, as seen from the list beside it. [showAppBottomSheet] asks for it: where there is one, what
/// would open as a sheet opens in the pane instead.
class DetailPaneScope extends InheritedWidget {
  const DetailPaneScope({super.key, required this.open, required super.child});

  /// Shows [builder]'s content in the pane under [label], in place of what it held; resolves to what the content pops with.
  final Future<T?> Function<T>(String label, WidgetBuilder builder) open;

  /// The pane [context]'s list sits beside, or null on a phone and anywhere outside a list.
  static DetailPaneScope? maybeOf(BuildContext context) => context.getInheritedWidgetOfExactType<DetailPaneScope>();

  @override
  bool updateShouldNotify(DetailPaneScope oldWidget) => false;
}
