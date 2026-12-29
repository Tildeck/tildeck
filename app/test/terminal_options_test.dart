import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/terminal/terminal_options.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/about_settings.dart';
import 'package:tildeck/ui/font_choice.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';
import 'package:xterm/xterm.dart';

Widget app(Widget child) => MaterialApp(
  theme: buildTheme(Brightness.dark),
  locale: const Locale('en'),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: Scaffold(body: child),
);

TerminalSession connected() =>
    TerminalSession(const ConnectionTarget(host: 'web.example.com', username: 'ops'))..state = SessionState.connected;

void main() {
  test('options come from the preferences, and only valid ones', () {
    const defaults = TerminalOptions();
    final none = TerminalOptions.of(const PreferencesEntry());
    expect(
      (none.fontFamily, none.lineHeight, none.cursor, none.bell, none.scrollback, none.copyOnSelect),
      (defaults.fontFamily, 1.2, TerminalCursorType.block, BellMode.visual, 10000, false),
    );

    final chosen = TerminalOptions.of(
      const PreferencesEntry(
        fontFamily: 'Consolas',
        lineHeight: 1.4,
        cursorStyle: 'bar',
        bell: 'none',
        scrollback: 50000,
        copyOnSelect: true,
      ),
    );
    expect(
      (chosen.fontFamily, chosen.lineHeight, chosen.cursor, chosen.bell, chosen.scrollback, chosen.copyOnSelect),
      ('Consolas', 1.4, TerminalCursorType.verticalBar, BellMode.none, 50000, true),
    );
    expect(chosen.fontFallback, [
      'JetBrainsMono',
      'SymbolsNerdFontMono',
    ], reason: 'a missing system font falls back to the bundled one, and prompt icons to their own');
    expect(defaults.fontFallback, ['SymbolsNerdFontMono']);

    // From another device or version: out of range, unknown.
    final odd = TerminalOptions.of(
      const PreferencesEntry(lineHeight: 9, cursorStyle: 'blink', bell: 'loud', scrollback: 7),
    );
    expect(
      (odd.lineHeight, odd.cursor, odd.bell, odd.scrollback),
      (1.2, TerminalCursorType.block, BellMode.visual, 10000),
    );
  });

  test('the fonts offered are the bundled ones and those of the system', () {
    const bundled = [
      'JetBrainsMono',
      'FiraCode',
      'SourceCodePro',
      'UbuntuMono',
      'DejaVuSansMono',
      'MesloLGS',
      'CascadiaCode',
    ];
    expect(terminalFonts(windows: true, android: false).map((f) => f.family), [
      ...bundled,
      'Cascadia Mono',
      'Consolas',
      'Courier New',
    ]);
    expect(terminalFonts(windows: false, android: true).map((f) => f.family), [...bundled, 'monospace']);
  });

  testWidgets(
    'on Windows any installed font can be named, and leaving that question keeps the font',
    (tester) async {
      var font = 'FiraCode';
      await tester.pumpWidget(
        app(
          StatefulBuilder(
            builder: (context, setState) =>
                FontDropdown(value: font, onChanged: (family) => setState(() => font = family)),
          ),
        ),
      );
      Future<void> choose(String label) async {
        await tester.tap(find.byKey(const ValueKey('terminalFont')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
      }

      await choose('Another installed font...');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Fira Code'), findsOneWidget);
      expect(font, 'FiraCode');

      await choose('Another installed font...');
      await tester.enterText(find.byKey(const ValueKey('newName')), ' Iosevka Term ');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('confirmName')));
      await tester.pumpAndSettle();
      expect(font, 'Iosevka Term');
      expect(find.text('Iosevka Term'), findsOneWidget);

      await choose('Meslo LG S');
      expect(font, 'MesloLGS');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('bundled fonts, libraries, and system logos are on the licences page', (tester) async {
    registerBundledLicences();
    final entries = (await tester.runAsync(() => LicenseRegistry.licenses.toList()))!;
    for (final font in bundledFonts) {
      final licence = entries.where((entry) => entry.packages.contains(font.label));
      expect(licence, hasLength(1), reason: font.label);
      expect(licence.single.paragraphs.length, greaterThan(5), reason: font.label);
    }
    for (final (library, words) in [
      ('YubiKit', 'Apache License'),
      ('JSpecify', 'Apache License'),
      ('SLF4J', 'QOS.ch'),
      ('go-mssqldb', 'Microsoft Corporation'),
      ('mssql-always-encrypted', 'Swisscom'),
      ('sqlexp', 'The Go Authors'),
      ('civil', 'Apache License'),
      ('google/uuid', 'Google Inc.'),
      ('decimal', 'Spring, Inc.'),
      ('Go', 'The Go Authors'),
      ('System logos', 'Rocky Enterprise Software Foundation'),
    ]) {
      final licence = entries.where((entry) => entry.packages.contains(library));
      expect(licence, hasLength(1), reason: library);
      expect(licence.single.paragraphs.map((paragraph) => paragraph.text).join(' '), contains(words), reason: library);
    }
  });

  testWidgets('a visual bell flashes the screen; with no bell nothing shows', (tester) async {
    final session = connected();
    addTearDown(session.dispose);
    await tester.pumpWidget(app(TerminalPanel(session: session, showKeyBar: false, onReconnect: () {})));
    session.terminal.write('\x07');
    await tester.pump();
    expect(find.byKey(const ValueKey('bellFlash')), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('bellFlash')), findsNothing);

    await tester.pumpWidget(
      app(
        TerminalPanel(
          session: session,
          showKeyBar: false,
          onReconnect: () {},
          options: const TerminalOptions(bell: BellMode.none),
        ),
      ),
    );
    session.terminal.write('\x07');
    await tester.pump();
    expect(find.byKey(const ValueKey('bellFlash')), findsNothing);
  });

  testWidgets('the cursor and font follow the options', (tester) async {
    final session = connected();
    addTearDown(session.dispose);
    await tester.pumpWidget(
      app(
        TerminalPanel(
          session: session,
          showKeyBar: false,
          onReconnect: () {},
          options: const TerminalOptions(cursor: TerminalCursorType.underline, fontFamily: 'Consolas', lineHeight: 1.5),
        ),
      ),
    );
    final view = tester.widget<TerminalView>(find.byType(TerminalView));
    expect(view.cursorType, TerminalCursorType.underline);
    expect((view.textStyle.fontFamily, view.textStyle.height), ('Consolas', 1.5));
    expect(view.textStyle.fontFamilyFallback.first, 'JetBrainsMono');
  });

  testWidgets('copy on select copies a finished selection once', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final session = connected();
    addTearDown(session.dispose);
    session.terminal.write('hello world\r\n');
    await tester.pumpWidget(
      app(
        TerminalPanel(
          session: session,
          showKeyBar: false,
          onReconnect: () {},
          options: const TerminalOptions(copyOnSelect: true),
        ),
      ),
    );
    final buffer = session.terminal.buffer;
    session.controller.setSelection(buffer.createAnchor(0, 0), buffer.createAnchor(5, 0));
    await tester.pump(const Duration(milliseconds: 100));
    expect(copied, isEmpty, reason: 'not while the selection may still change');
    await tester.pump(const Duration(milliseconds: 400));
    expect(copied, ['hello']);
    session.controller.notifyListeners();
    await tester.pump(const Duration(milliseconds: 400));
    expect(copied, ['hello'], reason: 'the same selection once');
  });
}
