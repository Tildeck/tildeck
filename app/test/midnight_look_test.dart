import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/arrival.dart';
import 'package:tildeck/ui/choice_field.dart';
import 'package:tildeck/ui/host_avatar.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';

import 'golden_test.dart' show loadFonts;
import 'shell_harness.dart';

void main() {
  setUpAll(loadFonts);

  Future<Shell> start(WidgetTester tester, ThemePalette palette, {Size size = const Size(1280, 800)}) => Shell.start(
    tester,
    size: size,
    device: DeviceSettings(palette: palette),
  );

  for (final (platform, height) in [(TargetPlatform.windows, 36.0), (TargetPlatform.android, 48.0)]) {
    testWidgets('every button and field takes the same height on ${platform.name}', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.dark, palette: ThemePalette.midnight),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: Column(
              children: [
                FilledButton(onPressed: () {}, child: const Text('Save')),
                FilledButton.icon(onPressed: () {}, icon: const Icon(Icons.add), label: const Text('Add')),
                OutlinedButton(onPressed: () {}, child: const Text('Close')),
                OutlinedButton.icon(onPressed: () {}, icon: const Icon(Icons.sort), label: const Text('Sort')),
                TextButton(onPressed: () {}, child: const Text('Cancel')),
                SegmentedButton(
                  segments: const [
                    ButtonSegment(value: 1, label: Text('SSH')),
                    ButtonSegment(value: 2, label: Text('Telnet')),
                  ],
                  selected: const {1},
                  onSelectionChanged: (_) {},
                ),
                const TextField(key: ValueKey('plain')),
                const TextField(
                  key: ValueKey('search'),
                  decoration: InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search'),
                ),
                ChoiceField(label: 'Key', value: null, options: const {}, emptyLabel: 'No key', onChanged: (_) {}),
              ],
            ),
          ),
        ),
      );
      for (final control in [
        find.widgetWithText(FilledButton, 'Save'),
        find.widgetWithText(FilledButton, 'Add'),
        find.widgetWithText(OutlinedButton, 'Close'),
        find.widgetWithText(OutlinedButton, 'Sort'),
        find.widgetWithText(TextButton, 'Cancel'),
        find.byType(SegmentedButton<int>),
        find.byKey(const ValueKey('plain')),
        find.byKey(const ValueKey('search')),
        find.byType(ChoiceField),
      ]) {
        expect(tester.getSize(control).height, moreOrLessEquals(height, epsilon: 0.5), reason: '$control');
      }
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets('a host with an open connection has a dot until the connection ends', (tester) async {
    final shell = await start(tester, ThemePalette.midnight);
    expect(shell.shows('connected-alpha'), isFalse);
    await shell.tap('host-alpha');
    await shell.tap('nav-hosts');
    expect(shell.shows('connected-alpha'), isTrue);
    expect(shell.shows('connected-beta'), isFalse);
    shell.connector.last('alpha.test').hangUp();
    await shell.settle();
    expect(shell.shows('connected-alpha'), isFalse);
  });

  testWidgets('a host that is saved from its open connection has a dot', (tester) async {
    final shell = await Shell.start(
      tester,
      size: const Size(1280, 800),
      device: const DeviceSettings(palette: ThemePalette.midnight),
      hosts: [],
    );
    await tester.enterText(shell.key('hostSearch'), 'telnet 10.0.0.9');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await shell.settle();
    await shell.tap('saveOffered');
    await shell.settle(30);
    await shell.tap('nav-hosts');
    await tester.enterText(shell.key('hostSearch'), '');
    await shell.settle();
    final dot = 'connected-${shell.vault.hosts.single.id}';
    expect(shell.shows(dot), isTrue);
    final session = tester.widget<TerminalPanel>(find.byType(TerminalPanel, skipOffstage: false)).session;
    session.disconnect();
    await shell.settle();
    expect(shell.shows(dot), isFalse);
    session.reconnect(session.target.signingInWith(const LoginDetails(username: 'ops'))).ignore();
    await shell.settle();
    expect(shell.shows(dot), isTrue);
    await tester.tap(shell.key('tab-0'), buttons: kSecondaryMouseButton);
    await shell.settle();
    await shell.tap('tabDuplicate');
    await tester.tap(shell.key('tab-0'), buttons: kMiddleMouseButton);
    await shell.settle();
    if (shell.shows('confirmClose')) await shell.tap('confirmClose');
    expect(shell.connector.opened['10.0.0.9'], hasLength(3));
    await shell.tap('nav-hosts');
    expect(shell.shows(dot), isTrue);
  });

  testWidgets('a host has no dot once its tab is closed', (tester) async {
    final shell = await start(tester, ThemePalette.midnight);
    await shell.tap('host-alpha');
    await shell.tap('nav-hosts');
    expect(shell.shows('connected-alpha'), isTrue);
    await tester.tap(shell.key('tab-0'), buttons: kMiddleMouseButton);
    await shell.settle();
    if (shell.shows('confirmClose')) await shell.tap('confirmClose');
    expect(shell.shows('tab-0'), isFalse);
    expect(shell.shows('connected-alpha'), isFalse);
  });

  testWidgets('the default look has no dot', (tester) async {
    final shell = await start(tester, ThemePalette.tildeck);
    await shell.tap('host-alpha');
    await shell.tap('nav-hosts');
    expect(shell.shows('connected-alpha'), isFalse);
  });

  for (final (palette, named) in [(ThemePalette.midnight, true), (ThemePalette.tildeck, false)]) {
    testWidgets('the editor in ${palette.name} says ${named ? 'which host it edits' : 'what it does'}', (tester) async {
      final shell = await start(tester, palette);
      await shell.tap('hostMenu-alpha');
      await shell.tap('hostEdit');
      Finder title(String text) => find.descendant(of: find.byType(AppBar), matching: find.text(text));
      expect(title('alpha'), named ? findsOneWidget : findsNothing);
      expect(title('Edit host'), named ? findsNothing : findsOneWidget);
    });
  }

  testWidgets('the name and the icon above the editor follow what is typed and chosen', (tester) async {
    final shell = await start(tester, ThemePalette.midnight);
    await shell.tap('hostMenu-alpha');
    await shell.tap('hostEdit');
    Finder above(Finder what) => find.descendant(of: find.byType(AppBar), matching: what);
    await tester.enterText(shell.key('hostName'), 'Shop');
    await shell.settle();
    expect(above(find.text('Shop')), findsOneWidget);
    expect(above(find.text('alpha')), findsNothing);
    await tester.enterText(shell.key('hostName'), '');
    await shell.settle();
    expect(above(find.text('alpha.test')), findsOneWidget);
    await tester.ensureVisible(shell.key('part-look'));
    await shell.settle();
    await tester.tap(find.descendant(of: shell.key('part-look'), matching: find.byType(ListTile)));
    await shell.settle();
    await shell.tap('tint-red');
    expect(tester.widget<HostAvatar>(above(find.byType(HostAvatar))).tint, HostTint.red);
  });

  testWidgets('an unrelated setting does not build the colours of an open terminal again', (tester) async {
    final shell = await start(tester, ThemePalette.midnight);
    await shell.tap('host-alpha');
    ThemeData inTerminal() => Theme.of(tester.element(shell.key('terminalStatusLine')));
    final before = inTerminal().extension<TildeckColors>();
    await shell.settings.update(shell.settings.value.copyWith(toldBackgroundLimits: true));
    await shell.settle();
    expect(inTerminal().extension<TildeckColors>(), same(before));
    await shell.settings.update(shell.settings.value.copyWith(palette: ThemePalette.tildeck));
    await shell.settle();
    expect(tester.element(shell.key('terminalStatusLine')).shape.layered, isFalse);
  });

  for (final (palette, fades) in [(ThemePalette.midnight, true), (ThemePalette.tildeck, false)]) {
    testWidgets('a section of ${palette.name} ${fades ? 'fades in' : 'is there at once'}', (tester) async {
      final shell = await start(tester, palette);
      double shown() => tester
          .widget<FadeTransition>(
            find.descendant(of: find.byType(Arrival), matching: find.byType(FadeTransition)).first,
          )
          .opacity
          .value;
      expect(shown(), 1);
      await tester.tap(shell.key('nav-snippets'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(shown(), fades ? inExclusiveRange(0, 1) : 1);
      await tester.pump(const Duration(milliseconds: 140));
      expect(shown(), 1);
    });
  }
}
