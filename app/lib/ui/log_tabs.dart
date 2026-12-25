import 'package:flutter/material.dart';

import 'desktop_sidebar.dart' show isDesktopLayout;

typedef LogPageBuilder = Widget Function(VoidCallback leave);

class LogTabs extends InheritedWidget {
  const LogTabs({super.key, required this.open, required super.child});

  final Future<void> Function(String title, LogPageBuilder page) open;

  @override
  bool updateShouldNotify(LogTabs old) => false;
}

Future<void> openLogPage(BuildContext context, {required String title, required LogPageBuilder page}) {
  final tabs = isDesktopLayout(context) ? context.getInheritedWidgetOfExactType<LogTabs>() : null;
  if (tabs != null) return tabs.open(title, page);
  final navigator = Navigator.of(context);
  return navigator.push(MaterialPageRoute<void>(builder: (_) => page(navigator.pop)));
}

class LogPages extends StatelessWidget {
  const LogPages({super.key, this.navigator, required this.first});

  final GlobalKey<NavigatorState>? navigator;
  final Widget first;

  @override
  Widget build(BuildContext context) => NotificationListener<NavigationNotification>(
    onNotification: (_) => true,
    child: Navigator(
      key: navigator,
      onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => first),
    ),
  );
}
