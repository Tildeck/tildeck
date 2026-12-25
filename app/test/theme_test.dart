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

  test('the quiet text and the places of the sidebar are readable in every look', () {
    for (final palette in ThemePalette.values) {
      for (final brightness in Brightness.values) {
        final c = TildeckColors.of(palette, brightness);
        for (final (what, ink, ground) in [
          ('muted on the page', c.muted, c.page),
          ('muted on a card', c.muted, c.raised),
          ('muted on a card under the pointer', c.muted, c.cardHover),
          ('muted in a field', c.muted, c.field),
          ('muted in a well', c.muted, c.well),
          ('a group name', c.groupInk, c.page),
          ('a place', c.deskMuted, c.desk),
          ('the place shown', c.navShownInk, Color.alphaBlend(c.navShown, c.desk)),
        ]) {
          expect(contrast(ink, ground), greaterThanOrEqualTo(4.5), reason: '$what, ${palette.name} ${brightness.name}');
        }
      }
    }
  });
}
