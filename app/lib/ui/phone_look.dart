import 'package:flutter/cupertino.dart' show CupertinoPageTransition;
import 'package:flutter/material.dart';

import '../theme.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;

class PhoneLook extends StatefulWidget {
  const PhoneLook({super.key, required this.child});

  final Widget child;

  @override
  State<PhoneLook> createState() => _PhoneLookState();
}

class _PhoneLookState extends State<PhoneLook> {
  ThemeData? _from;
  late ThemeData _look;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (!identical(theme, _from)) {
      _from = theme;
      _look = themeOf(context.colors.onPhone, theme.brightness, context.shape.onPhone).copyWith(
        pageTransitionsTheme: const PageTransitionsTheme(
          builders: {
            TargetPlatform.android: _SlideTransitionsBuilder(),
            TargetPlatform.iOS: _SlideTransitionsBuilder(),
          },
        ),
      );
    }
    return Theme(data: isDesktopLayout(context) ? theme : _look, child: widget.child);
  }
}

class _SlideTransitionsBuilder extends PageTransitionsBuilder {
  const _SlideTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => CupertinoPageTransition(
    primaryRouteAnimation: animation,
    secondaryRouteAnimation: secondaryAnimation,
    linearTransition: false,
    child: child,
  );
}
