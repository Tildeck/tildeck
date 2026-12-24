import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/theme.dart';

void main() {
  double contrast(Color a, Color b) {
    final lights = [a.computeLuminance(), b.computeLuminance()];
    return (lights.reduce(max) + 0.05) / (lights.reduce(min) + 0.05);
  }

  test('the action of a message bar is readable in every look', () {
    for (final palette in ThemePalette.values) {
      for (final brightness in Brightness.values) {
        final bar = buildTheme(brightness, palette: palette).snackBarTheme;
        expect(
          contrast(bar.actionTextColor!, bar.backgroundColor!),
          greaterThanOrEqualTo(4.5),
          reason: '${palette.name} ${brightness.name}',
        );
      }
    }
  });
}
