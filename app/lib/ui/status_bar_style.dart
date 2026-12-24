import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;

class StatusBarStyle extends StatelessWidget {
  const StatusBarStyle({super.key, required this.over, required this.child});

  final Color over;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final behind = ThemeData.estimateBrightnessForColor(over);
    return AnnotatedRegion(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarBrightness: behind,
        statusBarIconBrightness: behind == Brightness.dark ? Brightness.light : Brightness.dark,
      ),
      child: child,
    );
  }
}
