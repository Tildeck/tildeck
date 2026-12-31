import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:dartssh2/dartssh2.dart' show SSHClient;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tildeck/database/database_kind.dart';
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/platform/background_connections.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/connection_log.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/signer.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/terminal/terminal_themes.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/file_dialogs.dart';
import 'package:tildeck/ui/files_page.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/ui/session_tab.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/updates.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/when_unlocked.dart';
import 'package:xterm/xterm.dart' show TerminalView;

import 'android_keyboard.dart';
import 'fake_files.dart';
import 'golden_test.dart' show loadFonts;
import 'shell_harness.dart';
import 'test_secrets.dart';

const phone = Size(360, 740);
const desktop = Size(1280, 800);

void main() {
  setUpAll(loadFonts);

  Future<void> open(Shell shell, String host) async {
    await shell.tap(shell.shows('nav-hosts') ? 'nav-hosts' : 'placeHosts');
    await shell.tap('host-$host');
  }

  Future<void> type(Shell shell, String text) async {
    await typeWithKeyboard(shell.tester, text);
    await shell.settle();
  }

  List<MethodCall> recordBackgroundCalls(WidgetTester tester) {
    backgroundConnectionsSupported = true;
    addTearDown(() => backgroundConnectionsSupported = Platform.isAndroid);
    final calls = <MethodCall>[];
    const channel = MethodChannel('tildeck/background');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    return calls;
  }

  List<String> tabNames(WidgetTester tester) => [
    for (var i = 0; find.byKey(ValueKey('tab-$i')).evaluate().isNotEmpty; i++)
      tester
          .widgetList<Text>(find.descendant(of: find.byKey(ValueKey('tab-$i')), matching: find.byType(Text)))
          .first
          .data!,
  ];

  testWidgets('connections follow the switch of the post-quantum key exchange, also while the vault is locked', (
    tester,
  ) async {
    final shell = await Shell.start(tester);
    expect(shell.connector.postQuantum(), isTrue);
    await tester.runAsync(() => shell.vault.put(shell.vault.preferences.copyWith(postQuantum: false)));
    await shell.settle();
    expect(shell.connector.postQuantum(), isFalse);
    await shell.lock();
    expect(shell.connector.postQuantum(), isFalse);
  });

  group('on a phone', () {
    testWidgets('the key bar opens the snippets, the commands, and the appearance of the session', (tester) async {
      final shell = await Shell.start(tester, size: phone, keyBar: true);
      await tester.runAsync(
        () => shell.vault.put(const SnippetEntry(id: 's', name: 'Two steps', command: 'cd /srv\nls\n\n')),
      );
      await open(shell, 'alpha');
      final alpha = shell.connector.last('alpha.test');

      await shell.tap('key-action:snippets');
      await shell.tester.longPress(shell.key('run-Two steps'));
      await shell.settle();
      await shell.tap('paste-Two steps');
      expect(alpha.typed, isEmpty, reason: 'each line would run, so it is asked first');
      await shell.tap('confirmLines');
      expect(alpha.typed, 'cd /srv\rls');

      await shell.tap('key-action:history');
      expect(shell.shows('searchCommands'), isTrue);
      expect(shell.shows('commandsEverywhere'), isTrue, reason: 'the saved commands too');
      await shell.back();

      await shell.tap('key-action:appearance');
      await shell.tap('textLarger');
      expect(tester.widget<TerminalView>(find.byType(TerminalView)).textStyle.fontSize, 15);
      await shell.tap('editKeyBar');
      expect(shell.shows('keyGroup-basic'), isTrue);
    });

    testWidgets('a session is full screen, and Back leads to where the user was without ending it', (tester) async {
      final left = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        left.add(call.method);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final shell = await Shell.start(tester, size: phone);
      await open(shell, 'alpha');
      expect(shell.shows('placeHosts'), isFalse, reason: 'no bottom bar beside a terminal');
      expect(shell.shows('sessionBack'), isTrue);

      await shell.back();
      expect(shell.shows('host-alpha'), isTrue);
      await shell.tap('placeConnections');
      await shell.tap('connection-0');
      expect(find.byType(TerminalPanel), findsOneWidget);
      await shell.back();
      expect(shell.shows('connection-0'), isTrue, reason: 'back to the list it was opened from');
      await shell.back();
      expect(shell.shows('host-alpha'), isTrue);
      expect(left, isNot(contains('SystemNavigator.pop')));

      await shell.back();
      expect(left, contains('SystemNavigator.pop'), reason: 'from the first screen the app is left');
      expect(shell.connector.last('alpha.test').closed, isFalse);
    });

    testWidgets('the status bar stays readable over a session, whatever setting of the device changes', (tester) async {
      tester.view.padding = const FakeViewPadding(top: 24);
      final shell = await Shell.start(tester, size: phone);
      await open(shell, 'alpha');
      Brightness? icons() => SystemChrome.latestStyle?.statusBarIconBrightness;
      Future<void> change(DeviceSettings Function(DeviceSettings) to) async {
        await tester.runAsync(() => shell.settings.update(to(shell.settings.value)));
        await shell.settle();
      }

      Future<void> terminalColours(String theme) async {
        await tester.runAsync(() => shell.vault.put(shell.vault.preferences.copyWith(terminalTheme: theme)));
        await shell.settle();
      }

      expect(icons(), Brightness.light);
      await change((now) => now.copyWith(downloadFolder: () => 'content://tree/folder'));
      expect(icons(), Brightness.light, reason: 'the bar under it is dark');
      await change((now) => now.copyWith(palette: ThemePalette.daylight));
      expect(icons(), Brightness.light, reason: 'the bar has the colours of the terminal, not of the app');
      await terminalColours('solarized-light');
      expect(icons(), Brightness.dark, reason: 'these terminal colours are light');
      await change((now) => now.copyWith(themeMode: ThemeMode.dark));
      expect(icons(), Brightness.dark);
      await change((now) => now.copyWith(themeMode: ThemeMode.light));
      await terminalColours('tildeck-dark');
      expect(icons(), Brightness.light);
      shell.vault.lock();
      await shell.settle();
      expect(icons(), Brightness.dark, reason: 'the unlock screen is light');
    });

    testWidgets('on a tablet the status bar lies on one colour from side to side', (tester) async {
      tester.view.padding = const FakeViewPadding(top: 24);
      final shell = await Shell.start(tester, size: const Size(1280, 800));
      await open(shell, 'alpha');
      final sidebar = tester.element(shell.key('content')).colors.desk;
      Color behind(double x) => tester
          .widgetList<ColoredBox>(
            find.byWidgetPredicate(
              (widget) => widget is ColoredBox && tester.getRect(find.byWidget(widget).first).contains(Offset(x, 12)),
            ),
          )
          .last
          .color;

      expect([behind(300), behind(700), behind(1270)], everyElement(sidebar));
      expect(SystemChrome.latestStyle?.statusBarIconBrightness, Brightness.light);
    });

    testWidgets('a long press on a session, in Connections and in the switcher, has its actions', (tester) async {
      final shell = await Shell.start(tester, size: const Size(360, 740));
      await shell.tap('host-alpha');
      await shell.tap('sessionBack');
      await shell.tap('host-beta');
      await shell.tap('sessionSwitcher');
      await tester.longPress(shell.key('switch-0'));
      await shell.settle();
      expect(shell.shows('switch-0'), isFalse);
      await shell.tap('tabRename');
      await tester.enterText(shell.key('tabName'), 'Morning');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await shell.settle();
      await shell.tap('sessionBack');
      await shell.tap('placeConnections');
      expect(find.descendant(of: shell.key('connection-0'), matching: find.text('Morning')), findsOneWidget);
      await tester.longPress(shell.key('connection-0'));
      await shell.settle();
      await shell.tap('tabDuplicate');
      expect(shell.connector.opened['alpha.test'], hasLength(2));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('open sessions are switched from the bar, by a swipe on it, and closed from the list', (tester) async {
      final shell = await Shell.start(tester, size: phone);
      for (final host in ['alpha', 'beta', 'gamma']) {
        await open(shell, host);
        if (host != 'gamma') await shell.tap('sessionBack');
      }
      Finder title(String name) => find.descendant(of: shell.key('sessionSwitcher'), matching: find.text(name));
      expect(title('gamma'), findsOneWidget);
      expect(find.descendant(of: shell.key('sessionCount'), matching: find.text('3')), findsOneWidget);

      await shell.tap('sessionSwitcher');
      await shell.tap('switch-0');
      expect(title('alpha'), findsOneWidget);
      await tester.fling(shell.key('sessionSwitcher'), const Offset(-120, 0), 800);
      await shell.settle();
      expect(title('beta'), findsOneWidget);
      await tester.fling(shell.key('sessionSwitcher'), const Offset(120, 0), 800);
      await shell.settle();
      expect(title('alpha'), findsOneWidget);

      await shell.tap('sessionBack');
      await shell.tap('placeConnections');
      await tester.tap(find.descendant(of: shell.key('connection-1'), matching: find.byIcon(Icons.close_rounded)));
      await shell.settle();
      await shell.tap('confirmClose');
      expect(shell.connector.last('beta.test').closed, isTrue);
      expect(shell.shows('connection-1'), isTrue);
      expect(shell.shows('connection-2'), isFalse);
    });

    testWidgets('the hosts come first: the search stays, and the other pages open from the menu', (tester) async {
      final shell = await Shell.start(tester, size: phone, hosts: [for (var i = 10; i < 40; i++) telnetHost('host$i')]);
      await shell.tap('openMenu');
      for (final page in ['keys', 'identities', 'snippets', 'knownHosts', 'forwards', 'history']) {
        expect(shell.shows('nav-$page'), isTrue, reason: page);
      }
      await shell.back();
      expect(shell.shows('nav-keys'), isFalse);
      expect(tester.getRect(shell.key('host-host10')).bottom, lessThan(phone.height * 0.55));
      final search = tester.getRect(shell.key('hostSearch'));
      await tester.drag(shell.key('host-host12'), const Offset(0, -900));
      await shell.settle();
      expect(shell.shows('host-host10'), isFalse, reason: 'the list was scrolled');
      expect(tester.getRect(shell.key('hostSearch')), search);
      await tester.dragFrom(tester.getCenter(find.byType(HostsPage)), const Offset(0, 2000));
      await shell.settle();
      await shell.openFromMenu('knownHosts');
      await shell.settle(30);
      expect(shell.shows('openMenu'), isFalse);
      expect(shell.shows('nav-knownHosts'), isFalse, reason: 'the menu closed behind the page');
      await shell.back();
      await shell.settle(30);
      await shell.tap('placeSettings');
      expect(shell.shows('settings-terminalLook'), isTrue);
      await shell.back();
      expect(shell.shows('openMenu'), isTrue);
    });

    testWidgets('a session that ended is closed from its message, which a computer leaves to the tab', (tester) async {
      final shell = await Shell.start(tester, size: phone);
      await open(shell, 'alpha');
      expect(shell.shows('closeEnded'), isFalse);
      shell.connector.last('alpha.test').hangUp();
      await shell.settle();
      await shell.resize(const Size(1280, 800));
      expect(shell.shows('reconnectNow'), isTrue);
      expect(shell.shows('closeEnded'), isFalse);
      await shell.resize(phone);
      await shell.tap('closeEnded');
      expect(shell.shows('confirmClose'), isFalse, reason: 'nothing is interrupted');
      expect(shell.shows('sessionSwitcher'), isFalse);
      expect(shell.shows('hostSearch'), isTrue);
    });

    testWidgets('an open session is closed from its own bar, after a question', (tester) async {
      final shell = await Shell.start(tester, size: phone);
      await open(shell, 'alpha');
      await shell.tap('sessionClose');
      expect(shell.connector.last('alpha.test').closed, isFalse, reason: 'not before the answer');
      await shell.tap('confirmClose');
      expect(shell.connector.last('alpha.test').closed, isTrue);
      expect(shell.shows('sessionSwitcher'), isFalse);
      expect(shell.shows('hostSearch'), isTrue);
    });
  });

  group('nothing covers a terminal', () {
    Rect rectOf(Shell shell, String key) => shell.tester.getRect(shell.key(key));
    Rect terminal(Shell shell) => shell.tester.getRect(find.byType(TerminalView).last);

    testWidgets('the offer to save a new host stands above it, and is answered or closed', (tester) async {
      final shell = await Shell.start(tester, size: phone, keyBar: true);
      Future<void> connectTo(String host) async {
        await shell.tap('hostSearch');
        tester.testTextInput.enterText('telnet $host.test');
        await shell.settle();
        await shell.tap('quickTarget');
        expect(find.text('Save'), findsOneWidget);
        expect(tester.getRect(find.text('Save')).bottom, lessThanOrEqualTo(terminal(shell).top));
      }

      await connectTo('new');
      await shell.tap('key-esc');
      expect(shell.connector.last('new.test').typed, '\x1b', reason: 'the key bar works meanwhile');
      await shell.tap('dismissOffer');
      expect(find.text('Save'), findsNothing);
      await shell.back();

      await connectTo('other');
      await tester.pump(const Duration(minutes: 5));
      await shell.tap('saveOffered');
      expect(shell.vault.hosts.map((host) => host.name), contains('other.test'));
      expect(find.text('Save'), findsNothing);
    });

    testWidgets('on a phone its tools are in the menu of the session', (tester) async {
      final shell = await Shell.start(tester, size: phone, keyBar: true);
      await open(shell, 'alpha');
      expect(shell.shows('terminalMenu'), isFalse);
      expect(shell.shows('terminalSearch'), isFalse);
      shell.connector.last('alpha.test').send('one two one');
      await shell.settle();
      await shell.tap('sessionMenu');
      await shell.tap('sessionFind');
      expect(shell.shows('terminalSearchField'), isTrue);
      await shell.back();
      await open(shell, 'alpha');
      await shell.tap('sessionMenu');
      await shell.tap('sessionAppearance');
      expect(shell.shows('textLarger'), isTrue);
    });

    testWidgets('on the desktop its buttons are in the line below it, in a split view too', (tester) async {
      final shell = await Shell.start(tester, size: desktop);
      await open(shell, 'alpha');
      await open(shell, 'beta');
      await shell.tap('splitView');
      final views = [
        for (final view in find.byType(TerminalView).evaluate()) tester.getRect(find.byWidget(view.widget)),
      ];
      expect(views, hasLength(2));
      for (final name in ['terminalMenu', 'terminalSearch']) {
        expect(shell.key(name), findsNWidgets(2));
        for (var i = 0; i < 2; i++) {
          final button = tester.getRect(shell.key(name).at(i));
          expect(views.any((view) => view.overlaps(button)), isFalse, reason: name);
        }
      }
      for (final name in ['paneHandle-0', 'paneHandle-1', 'paneRemove-0', 'paneRemove-1']) {
        expect(views.any((view) => view.overlaps(rectOf(shell, name))), isFalse, reason: name);
      }
    });
  });

  testWidgets('on the desktop the look of the terminals changes beside them, and Back closes that first', (
    tester,
  ) async {
    final shell = await Shell.start(tester, size: desktop);
    await open(shell, 'alpha');
    await shell.tap('terminalMenu');
    await shell.tap('terminal-appearance');
    expect(shell.shows('terminalSidePanel'), isTrue);
    await shell.tap('theme-nord');
    expect(shell.vault.preferences.terminalTheme, 'nord');
    await shell.back();
    expect(shell.shows('terminalSidePanel'), isFalse);
    expect(find.byType(TerminalPanel), findsOneWidget);
    await shell.back();
    expect(shell.shows('hostSearch'), isTrue);
  });

  testWidgets('a host shows its own colours, and the look is then changed for it alone', (tester) async {
    final shell = await Shell.start(
      tester,
      size: desktop,
      hosts: [
        HostEntry.fromJson('alpha', {...telnetHost('alpha').dataJson(), 'terminal_theme': 'monokai'}),
        telnetHost('beta'),
      ],
    );
    String shown() {
      final panel = tester.widget<TerminalPanel>(find.byType(TerminalPanel).last);
      return terminalThemes.firstWhere((named) => named.theme == panel.theme).id;
    }

    await open(shell, 'beta');
    expect(shown(), 'tildeck-dark');
    await open(shell, 'alpha');
    expect(shown(), 'monokai');
    await shell.tap('terminalMenu');
    await shell.tap('terminal-appearance');
    expect(find.text('Only for alpha'), findsNWidgets(2), reason: 'the font and the colours');
    Future<void> chooseFont(String label) async {
      await shell.tap('terminalFont');
      await tester.tap(find.text(label).last);
      await shell.settle();
    }

    String font() => tester.widget<TerminalPanel>(find.byType(TerminalPanel).last).options.fontFamily;
    await chooseFont('Meslo LG S');
    expect(font(), 'MesloLGS');
    expect(shell.vault.entry<HostEntry>('alpha')!.terminalFont, 'MesloLGS');
    expect(shell.vault.preferences.fontFamily, isNull);
    await open(shell, 'beta');
    expect(find.text('The same on all your devices.'), findsNWidgets(2));
    await chooseFont('Cascadia Code');
    expect(font(), 'CascadiaCode');
    expect(shell.vault.preferences.fontFamily, 'CascadiaCode');

    await open(shell, 'alpha');
    await shell.tap('theme-nord');
    expect(shown(), 'nord');
    expect(shell.vault.entry<HostEntry>('alpha')!.terminalTheme, 'nord');
    expect(shell.vault.preferences.terminalTheme, isNull);
  });

  testWidgets('a host shows its own font and size, and suggests the commands that were run on it', (tester) async {
    final shell = await Shell.start(
      tester,
      size: desktop,
      hosts: [
        HostEntry.fromJson('alpha', {
          ...telnetHost('alpha').dataJson(),
          'terminal_font': 'FiraCode',
          'terminal_font_size': 19,
        }),
        telnetHost('beta'),
      ],
    );
    TerminalPanel panel() => tester.widget<TerminalPanel>(find.byType(TerminalPanel).last);
    (String, double) shown() => (panel().options.fontFamily, panel().fontSize);

    Future<void> atPrompt(String host) async {
      shell.connector.last(host).send(r'ops@web:~$ ');
      await shell.settle();
    }

    await open(shell, 'beta');
    expect(shown(), ('JetBrainsMono', 14.0));
    await open(shell, 'alpha');
    expect(shown(), ('FiraCode', 19.0));

    await atPrompt('alpha.test');
    panel().session.terminal.textInput('uptime -p');
    shell.connector.last('alpha.test').send('uptime -p');
    await shell.settle();
    panel().session.terminal.textInput('\r');
    await shell.settle();
    await open(shell, 'alpha');
    await atPrompt('alpha.test');
    expect(panel().session.commands, isEmpty);
    panel().session.terminal.textInput('upt');
    shell.connector.last('alpha.test').send('upt');
    await shell.settle();
    expect(find.descendant(of: shell.key('suggestion-0'), matching: find.text('uptime -p')), findsOneWidget);

    await shell.tap('terminalMenu');
    await shell.tap('terminal-appearance');
    await shell.tap('sessionSuggestions');
    expect(panel().session.suggestionsPaused, isTrue);
  });

  testWidgets('all open tabs are saved as one workspace, which lists them beside the one shown', (tester) async {
    final shell = await Shell.start(tester, size: desktop);
    for (final host in ['alpha', 'beta', 'beta']) {
      await open(shell, host);
    }
    tester.widget<TerminalPanel>(find.byType(TerminalPanel).last).session.rename('logs');
    await shell.settle();
    await tester.tap(shell.key('tab-0'), buttons: kSecondaryButton);
    await shell.settle();
    await shell.tap('tabSaveWorkspace');
    await tester.enterText(shell.key('workspaceName'), 'Morning');
    await shell.tap('saveWorkspaceConfirm');
    expect(tabNames(tester), ['alpha', 'beta', 'logs']);

    for (var i = 0; i < 3; i++) {
      await tester.tap(shell.key('tab-0'), buttons: kMiddleMouseButton);
      await shell.settle();
      if (shell.shows('confirmClose')) await shell.tap('confirmClose');
    }
    expect(shell.shows('tab-0'), isFalse);
    await tester.tap(find.text('Morning \u00b7 3'));
    await shell.settle();
    expect(tabNames(tester), ['Morning']);
    expect(find.byType(TerminalPanel), findsOneWidget);
    expect(
      [
        for (var i = 0; i < 3; i++)
          tester.widgetList<Text>(find.descendant(of: shell.key('paneRow-$i'), matching: find.byType(Text))).first.data,
      ],
      ['alpha', 'beta', 'logs'],
    );
  });

  testWidgets('an ssh link fills the quick connect form, after the unlock, and connects to nothing', (tester) async {
    final shell = await Shell.start(tester, size: phone);
    Future<void> openLink(String link) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/navigation',
        const JSONMethodCodec().encodeMethodCall(MethodCall('pushRouteInformation', {'location': link})),
        (_) {},
      );
      await shell.settle();
    }

    await shell.lock();
    await openLink('ssh://ops@new.test:2222');
    expect(shell.shows('host'), isFalse);
    await shell.unlock();
    String field(String key) => tester
        .widget<EditableText>(find.descendant(of: shell.key(key), matching: find.byType(EditableText)))
        .controller
        .text;
    expect((field('host'), field('port'), field('username')), ('new.test', '2222', 'ops'));
    expect(shell.connector.opened, isEmpty);
    await shell.back();
    expect(shell.shows('host-alpha'), isTrue);
  });

  testWidgets('on Windows a link reaches the window that is open, and only a link does', (tester) async {
    final shell = await Shell.start(tester);
    Future<void> handOver(String argument) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'tildeck/link',
        const StandardMethodCodec().encodeMethodCall(MethodCall('open', argument)),
        (_) {},
      );
      await shell.settle();
    }

    await handOver('ssh -p 22 new.test');
    await handOver('file:///C:/new.test');
    expect(shell.shows('quickProtocol'), isFalse);
    await handOver('telnet://switch.test:2300');
    expect(find.text('switch.test'), findsOneWidget);
    expect(find.text('2300'), findsOneWidget);
    expect(shell.shows('username'), isFalse, reason: 'Telnet has no sign-in of its own');
    expect(shell.connector.opened, isEmpty);
  });

  testWidgets('no text is cut or broken inside a word on a narrow phone', (tester) async {
    for (final locale in ['en', 'he']) {
      final shell = await Shell.start(
        tester,
        size: phone,
        locale: locale,
        hosts: [HostEntry(id: 'web', name: 'web', host: 'web.test', username: 'ops', password: testSecret())],
      );
      void expectWhole(String page) {
        for (final text in find.byType(RichText).hitTestable().evaluate()) {
          final paragraph = text.renderObject! as RenderParagraph;
          final written = paragraph.text.toPlainText();
          final longestWord = paragraph.getMinIntrinsicWidth(double.infinity);
          expect(paragraph.didExceedMaxLines, isFalse, reason: '$locale $page: $written');
          expect(paragraph.size.width + 0.5, greaterThanOrEqualTo(longestWord), reason: '$locale $page: $written');
        }
      }

      expectWhole('hosts');
      await shell.openFromMenu('forwards');
      expectWhole('forwards');
      await shell.tap('addForward');
      await shell.tap('saveForward');
      expectWhole('rule');
      await shell.back();
      await shell.back();
      await shell.openFromMenu('identities');
      await shell.tap('addIdentity');
      expectWhole('identity');
      await shell.back();
      await shell.back();
      await shell.tap('quickConnect');
      expectWhole('quick connect');
      await shell.back();
      await shell.tap('placeSettings');
      await shell.tap('settings-general');
      expectWhole('general');
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('empty pages lead on: to an import, and to the host a rule needs', (tester) async {
    final shell = await Shell.start(tester, size: phone, hosts: []);
    await shell.tap('importFirstHosts');
    expect(shell.shows('importPickFile'), isTrue);
    await shell.back();
    await shell.openFromMenu('forwards');
    await shell.tap('forwardsAddHost');
    expect(shell.shows('host'), isTrue);
  });

  testWidgets('all four arrows of the key bar are in sight on a narrow phone', (tester) async {
    final shell = await Shell.start(tester, size: phone, keyBar: true);
    await open(shell, 'alpha');
    for (final arrow in ['up', 'down']) {
      expect(tester.getRect(shell.key('key-$arrow')).right, lessThanOrEqualTo(phone.width - 42), reason: arrow);
    }
  });

  testWidgets('on a phone a tap on a tag opens the host, as the rest of its card does', (tester) async {
    final shell = await Shell.start(
      tester,
      size: phone,
      hosts: [
        telnetHost('alpha').copyWith(tags: ['nginx']),
      ],
    );
    await tester.tap(find.descendant(of: shell.key('host-alpha'), matching: find.text('nginx')));
    await shell.settle();
    expect(find.byType(TerminalPanel), findsOneWidget);
  });

  testWidgets('a new host is typed at once, also when the search had the keyboard', (tester) async {
    final shell = await Shell.start(tester, size: desktop);
    await shell.tap('hostSearch');
    await shell.tap('addHost');
    tester.testTextInput.enterText('web.example.com');
    await shell.settle();
    expect(tester.widget<TextField>(shell.key('hostSearch')).controller!.text, isEmpty);
    expect(find.descendant(of: shell.key('host'), matching: find.text('web.example.com')), findsOneWidget);
  });

  testWidgets('on a phone, Back ends the selection of hosts and stays where it is', (tester) async {
    final shell = await Shell.start(tester, size: phone);
    await tester.longPress(shell.key('host-alpha'));
    await shell.settle();
    expect(shell.shows('selectionBar'), isTrue);
    await shell.back();
    expect(shell.shows('selectionBar'), isFalse);
    expect(shell.shows('host-alpha'), isTrue);
  });

  testWidgets('no change of the layout, the tab, the split view, or the lock ever rebuilds a session', (tester) async {
    final shell = await Shell.start(
      tester,
      hosts: [
        telnetHost('alpha'),
        telnetHost('beta'),
        HostEntry(id: 'files', name: 'files', host: 'files.test', username: 'ops', password: testSecret()),
      ],
      connector: _NoSshConnector(),
    );
    await open(shell, 'alpha');
    await open(shell, 'beta');
    await shell.tap('nav-hosts');
    await tester.tap(shell.key('host-files'), buttons: kSecondaryButton);
    await shell.settle();
    await shell.tap('hostFiles');
    Set<State> states() => {
      ...tester.stateList(find.byType(TerminalPanel, skipOffstage: false)),
      ...tester.stateList(find.byType(FilesPage, skipOffstage: false)),
    };
    final before = states();
    expect(before, hasLength(3));

    await shell.tap('tab-0');
    await shell.tap('splitView');
    expect(find.byType(TerminalPanel), findsNWidgets(2));
    expect(states(), before);
    await shell.resize(phone);
    expect(states(), before);
    await shell.tap('sessionBack');
    await shell.lock();
    await shell.unlock();
    await shell.resize(const Size(1000, 700));
    await shell.tap('tab-1');
    expect(find.byType(FilesPage), findsOneWidget);
    await shell.tap('tab-0');
    await shell.tap('splitView');
    await shell.resize(desktop);
    expect(states(), before);
  });

  testWidgets('a terminal out of sight keeps its size, and shows at the new one', (tester) async {
    final shell = await Shell.start(tester, size: phone);
    await open(shell, 'alpha');
    final terminal = tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session.terminal;
    final size = (terminal.viewWidth, terminal.viewHeight);
    var resized = 0;
    terminal.onResize = (_, _, _, _) => resized++;
    await shell.tap('sessionBack');
    await shell.lock();
    await shell.unlock();
    await shell.tap('placeConnections');
    await shell.tap('connection-0');
    expect((terminal.viewWidth, terminal.viewHeight, resized), (size.$1, size.$2, 0));
    await shell.resize(const Size(740, 360));
    expect(terminal.viewWidth, greaterThan(size.$1));
  });

  testWidgets('a full-screen program can end while its terminal is out of sight', (tester) async {
    final shell = await Shell.start(tester, size: phone);
    await open(shell, 'alpha');
    shell.connector.last('alpha.test').send('\x1b[?1049h');
    await shell.settle();
    await shell.tap('sessionBack');
    shell.connector.last('alpha.test').send('\x1b[?1049l');
    await shell.settle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a split terminal is resized to its pane, and the line under it says so', (tester) async {
    final shell = await Shell.start(tester);
    await open(shell, 'alpha');
    await open(shell, 'beta');
    final terminal = tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session.terminal;
    final whole = terminal.viewWidth;
    await shell.tap('splitView');
    expect(terminal.viewWidth, lessThan(whole * 0.6));
    expect(find.text('${terminal.viewWidth} × ${terminal.viewHeight}'), findsWidgets);
  });

  testWidgets('typing goes to the visible terminal after a switch, a dialog, a split, and the unlock', (tester) async {
    final shell = await Shell.start(tester);
    await open(shell, 'alpha');
    await open(shell, 'beta');
    final alpha = shell.connector.last('alpha.test');
    final beta = shell.connector.last('beta.test');
    await type(shell, 'b1');
    expect((alpha.typed, beta.typed), ('', 'b1'));

    await shell.tap('tab-0');
    await type(shell, 'a1');
    expect((alpha.typed, beta.typed), ('a1', 'b1'));

    await shell.tap('openPalette');
    expect(find.byType(Dialog), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await shell.settle();
    expect(find.byType(Dialog), findsNothing);
    await type(shell, 'a2');
    expect(alpha.typed, 'a1a2');

    await shell.tap('splitView');
    await type(shell, 'a3');
    expect(alpha.typed, 'a1a2a3');

    await shell.lock();
    await shell.unlock();
    await type(shell, 'a4');
    expect((alpha.typed, beta.typed), ('a1a2a3a4', 'b1'));
  });

  testWidgets('the app\'s own keys do not reach the program in the terminal too', (tester) async {
    final shell = await Shell.start(tester);
    await open(shell, 'alpha');
    final alpha = shell.connector.last('alpha.test');
    const ctrl = LogicalKeyboardKey.controlLeft, shift = LogicalKeyboardKey.shiftLeft;
    for (final (held, key) in [
      ([ctrl, shift], LogicalKeyboardKey.keyT),
      ([ctrl, shift], LogicalKeyboardKey.keyL),
      ([ctrl, shift], LogicalKeyboardKey.keyP),
      ([ctrl, shift], LogicalKeyboardKey.keyS),
      ([ctrl], LogicalKeyboardKey.tab),
      ([ctrl, shift], LogicalKeyboardKey.tab),
      ([ctrl], LogicalKeyboardKey.comma),
      ([ctrl, shift], LogicalKeyboardKey.keyJ),
      ([ctrl, shift], LogicalKeyboardKey.keyB),
      ([ctrl, LogicalKeyboardKey.altLeft], LogicalKeyboardKey.digit1),
      ([ctrl, shift], LogicalKeyboardKey.keyW),
    ]) {
      if (!shell.vault.isUnlocked) await shell.unlock();
      await shell.tap('tab-0');
      await type(shell, '.');
      final before = alpha.typed;
      for (final modifier in held) {
        await tester.sendKeyDownEvent(modifier);
      }
      await tester.sendKeyEvent(key);
      for (final modifier in held) {
        await tester.sendKeyUpEvent(modifier);
      }
      await shell.settle();
      expect(alpha.typed, before, reason: '$key');
      Navigator.of(tester.element(find.byType(TerminalPanel, skipOffstage: false))).popUntil((route) => route.isFirst);
      await shell.settle();
    }
  });

  testWidgets('the keys of the shell and of other programs reach it', (tester) async {
    final shell = await Shell.start(tester);
    await open(shell, 'alpha');
    final alpha = shell.connector.last('alpha.test');
    const ctrl = LogicalKeyboardKey.controlLeft, alt = LogicalKeyboardKey.altLeft;
    for (final (held, key, sent) in [
      ([ctrl], LogicalKeyboardKey.slash, '\x1f'),
      ([ctrl], LogicalKeyboardKey.keyK, '\x0b'),
      ([ctrl], LogicalKeyboardKey.keyL, '\x0c'),
      ([ctrl], LogicalKeyboardKey.keyR, '\x12'),
      ([ctrl], LogicalKeyboardKey.keyW, '\x17'),
      ([alt], LogicalKeyboardKey.keyB, '\x1bb'),
      ([ctrl, alt], LogicalKeyboardKey.arrowLeft, '\x1b[1;7D'),
    ]) {
      final before = alpha.typed;
      for (final modifier in held) {
        await tester.sendKeyDownEvent(modifier);
      }
      await tester.sendKeyEvent(key);
      for (final modifier in held) {
        await tester.sendKeyUpEvent(modifier);
      }
      await shell.settle();
      expect(alpha.typed.substring(before.length), sent, reason: '$held $key');
    }
  });

  testWidgets('a session keeps its own text size through a reconnection, and a program\'s title ends with it', (
    tester,
  ) async {
    final shell = await Shell.start(tester);
    await open(shell, 'alpha');
    final session = tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session;
    double size() => tester.widget<TerminalView>(find.byType(TerminalView)).textStyle.fontSize;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.equal);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    shell.connector.last('alpha.test').send('\x1b]0;vim\x07');
    await shell.settle();
    expect((size(), session.programTitle.value), (15, 'vim'));

    shell.connector.last('alpha.test').hangUp();
    await shell.settle();
    expect((size(), session.programTitle.value), (15, null));
    await shell.tap('reconnectNow');
    expect(shell.connector.opened['alpha.test'], hasLength(2));
    expect(session.state, SessionState.connected);
    expect(size(), 15);
  });

  testWidgets('while the vault is locked the app takes none of its keys', (tester) async {
    final shell = await Shell.start(tester);
    await open(shell, 'alpha');
    shell.settings.update(shell.settings.value.copyWith(confirmClose: false)).ignore();
    await shell.lock();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await shell.settle();
    expect(shell.connector.last('alpha.test').closed, isFalse);
  });

  testWidgets('tabs are moved by dragging, duplicated in place, renamed, and reached with Ctrl+Alt and a digit', (
    tester,
  ) async {
    final shell = await Shell.start(tester);
    for (final host in ['alpha', 'beta', 'gamma']) {
      await open(shell, host);
    }
    expect(tabNames(tester), ['alpha', 'beta', 'gamma']);

    Future<void> drag(int from, int to, {required bool after}) async {
      final box = tester.getRect(shell.key('tab-$to'));
      final gesture = await tester.startGesture(
        tester.getCenter(shell.key('tab-$from')),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(0, 24));
      await tester.pump();
      await gesture.moveTo(Offset(after ? box.right - 6 : box.left + 6, box.center.dy));
      await tester.pump(const Duration(milliseconds: 40));
      expect(shell.shows('tabDropLine'), isTrue);
      await gesture.up();
      await shell.settle();
      expect(shell.shows('tabDropLine'), isFalse);
    }

    await drag(0, 2, after: true);
    expect(tabNames(tester), ['beta', 'gamma', 'alpha']);
    await drag(1, 0, after: false);
    expect(tabNames(tester), ['gamma', 'beta', 'alpha']);
    expect(shell.connector.opened.values.expand((c) => c).where((c) => c.closed), isEmpty);

    await tester.tap(shell.key('tab-0'), buttons: kSecondaryButton);
    await shell.settle();
    await shell.tap('tabDuplicate');
    expect(tabNames(tester), ['gamma', 'gamma', 'beta', 'alpha']);
    expect(shell.connector.opened['gamma.test'], hasLength(2));

    await tester.tap(shell.key('tab-2'));
    await tester.pump(const Duration(milliseconds: 40));
    await tester.tap(shell.key('tab-2'));
    await shell.settle();
    await tester.enterText(shell.key('tabName'), 'Lab');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await shell.settle();
    expect(tabNames(tester)[2], 'Lab');

    Future<void> goTo(LogicalKeyboardKey digit, {LogicalKeyboardKey alt = LogicalKeyboardKey.altLeft}) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(alt);
      await tester.sendKeyEvent(digit);
      await tester.sendKeyUpEvent(alt);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await shell.settle();
    }

    Finder shown(String name) => find.descendant(of: shell.key('shownTab'), matching: find.text(name));
    await goTo(LogicalKeyboardKey.digit1);
    expect(shown('gamma'), findsOneWidget);
    await goTo(LogicalKeyboardKey.digit9);
    expect(shown('alpha'), findsOneWidget);
    await goTo(LogicalKeyboardKey.digit3);
    expect(shown('Lab'), findsOneWidget);
    await goTo(LogicalKeyboardKey.digit1, alt: LogicalKeyboardKey.altRight);
    expect(shown('Lab'), findsOneWidget, reason: 'AltGr types a character on many keyboards');

    await shell.tap('newTab');
    await shell.tap('recent-alpha');
    await shell.settle();
    expect(shown('alpha'), findsOneWidget, reason: 'a recent host connects at once, in a new tab');
  });

  testWidgets('a tab is reconnected from its menu in the same terminal', (tester) async {
    final shell = await Shell.start(tester);
    await open(shell, 'alpha');
    shell.connector.last('alpha.test').send('first run\r\n');
    await shell.settle();
    await tester.longPress(shell.key('tab-0'));
    await shell.settle();
    await shell.tap('tabReconnect');
    expect(shell.connector.opened['alpha.test'], hasLength(2));
    expect(shell.connector.opened['alpha.test']!.first.closed, isTrue);
    shell.connector.last('alpha.test').send('second run');
    await shell.settle();
    final screen = tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session.terminal.buffer.getText();
    expect(screen, allOf(contains('first run'), contains('Connected again'), contains('second run')));
  });

  testWidgets('a reconnection takes the host as it is saved now, on the protocol the tab was opened with', (
    tester,
  ) async {
    const unreachable = '127.0.0.1';
    final both = HostEntry(
      id: 'switch',
      name: 'switch',
      host: unreachable,
      port: 1,
      username: 'ops',
      password: testSecret(),
      telnet: const TelnetAccess(),
    );
    final shell = await Shell.start(tester, hosts: [both]);
    await shell.tap('hostMenu-switch');
    await shell.tap('hostConnectTelnet');
    TerminalSession session() => tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session;
    Future<void> reconnect() async {
      await tester.longPress(shell.key('tab-0'));
      await shell.settle();
      await shell.tap('tabReconnect');
    }

    shell.vault.put(HostEntry.fromJson('switch', {...both.dataJson(), 'host': 'switch2.test'})).ignore();
    await reconnect();
    expect(session().target.protocol, ConnectionProtocol.telnet);
    expect(shell.connector.opened['switch2.test'], hasLength(1));

    shell.vault.put(HostEntry.fromJson('switch', {...both.dataJson(), 'telnet': null})).ignore();
    await reconnect();
    expect(session().target.protocol, ConnectionProtocol.ssh);
    expect(session().target.host, unreachable);
  });

  testWidgets('an address typed in the search opens a tab, and saving it is offered once', (tester) async {
    final shell = await Shell.start(tester, hosts: []);
    await tester.enterText(shell.key('hostSearch'), 'telnet 10.0.0.9');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await shell.settle();
    expect(shell.shows('offerToSave'), isTrue);
    await tester.tap(find.text('Save'));
    await shell.settle(30);
    expect(
      [for (final host in shell.vault.hosts) (host.host, host.protocol)],
      [('10.0.0.9', ConnectionProtocol.telnet)],
    );
    await tester.longPress(shell.key('tab-0'));
    await shell.settle();
    await shell.tap('tabDuplicate');
    expect(shell.connector.opened['10.0.0.9'], hasLength(2));
    expect(shell.shows('offerToSave'), isFalse);
  });

  testWidgets('a background tab marks new output, and one that asks for a password waits for the user', (tester) async {
    final shell = await Shell.start(tester);
    await open(shell, 'alpha');
    await open(shell, 'beta');
    shell.connector.last('alpha.test').send('done\r\n');
    await shell.settle();
    Finder mark(String key) => find.descendant(of: shell.key('tab-0'), matching: shell.key(key));
    expect(mark('tabUnread'), findsOneWidget);
    shell.connector.last('alpha.test').send('Password: ');
    await shell.settle();
    expect(mark('tabWaiting'), findsOneWidget);
    shell.connector.last('alpha.test').send('\r\nwelcome\r\n');
    await shell.settle();
    expect(mark('tabUnread'), findsOneWidget);
    await shell.tap('tab-0');
    expect(shell.shows('tabUnread'), isFalse);
  });

  testWidgets('closing what is open asks once, and can stop asking', (tester) async {
    final shell = await Shell.start(tester);
    for (final host in ['alpha', 'beta', 'gamma']) {
      await open(shell, host);
    }
    Future<void> closeOthers() async {
      await tester.tap(shell.key('tab-0'), buttons: kSecondaryButton);
      await shell.settle();
      await shell.tap('tabCloseOthers');
    }

    await closeOthers();
    expect(find.text('Close 2 open connections?'), findsOneWidget);
    await shell.tap('keepOpen');
    expect(tabNames(tester), hasLength(3));

    Future<AppExitResponse> quit(String? answer) async {
      final response = tester.binding.handleRequestAppExit();
      await shell.settle();
      if (answer != null) await shell.tap(answer);
      return response;
    }

    expect(await quit('keepOpen'), AppExitResponse.cancel);
    expect(await quit('confirmClose'), AppExitResponse.exit);

    await closeOthers();
    await shell.tap('dontAskAgain');
    await shell.tap('confirmClose');
    expect(tabNames(tester), ['alpha']);
    expect(shell.settings.value.confirmClose, isFalse);
    expect(await quit(null), AppExitResponse.exit);
    await tester.tap(shell.key('tab-0'), buttons: kMiddleMouseButton);
    await shell.settle();
    expect(shell.connector.last('alpha.test').closed, isTrue);
    expect(shell.shows('tab-0'), isFalse);
  });

  testWidgets('a tab closed while it connects leaves no connection behind', (tester) async {
    final shell = await Shell.start(tester);
    shell.connector.gate = Completer();
    await open(shell, 'alpha');
    await tester.tap(shell.key('tab-0'), buttons: kMiddleMouseButton);
    await shell.settle();
    expect(find.byType(AlertDialog), findsNothing);
    shell.connector.gate!.complete();
    await shell.settle();
    expect(shell.connector.last('alpha.test').closed, isTrue);
  });

  testWidgets('a snippet on several hosts is offered for SSH hosts only', (tester) async {
    final shell = await Shell.start(
      tester,
      hosts: [
        telnetHost('alpha'),
        HostEntry(
          id: 'ssh',
          name: 'Secure one',
          host: 'ssh.test',
          username: 'ops',
          password: testSecret(),
          telnet: const TelnetAccess(),
          opensWithTelnet: true,
        ),
      ],
      connector: _NoSshConnector(),
    );
    await tester.runAsync(
      () => shell.vault.put(SnippetEntry(id: shell.vault.newId(), name: 'Uptime', command: 'uptime')),
    );
    await open(shell, 'alpha');
    await shell.tap('openSnippetPicker');
    await shell.tap('run-Uptime');
    await shell.tap('runOnHosts-Uptime');
    final dialog = find.byType(AlertDialog);
    expect(find.descendant(of: dialog, matching: find.text('Secure one')), findsOneWidget);
    expect(find.descendant(of: dialog, matching: find.text('alpha')), findsNothing);
    await tester.tap(find.descendant(of: dialog, matching: find.text('Secure one')));
    await shell.settle();
    await tester.tap(find.descendant(of: dialog, matching: find.byType(FilledButton)));
    await shell.settle();
    final opened = tester.widgetList<TerminalPanel>(find.byType(TerminalPanel)).map((panel) => panel.session.target);
    expect(opened.map((target) => (target.host, target.protocol)), contains(('ssh.test', ConnectionProtocol.ssh)));
  });

  testWidgets('a forward is stopped from the connections while it still connects', (tester) async {
    final gate = Completer<void>();
    final shell = await Shell.start(
      tester,
      size: phone,
      hosts: [HostEntry(id: 'nas', name: 'NAS', host: 'nas.test', username: 'ops', password: testSecret())],
      connector: _NoSshConnector(gate.future),
    );
    await tester.runAsync(
      () => shell.vault.put(
        const PortForwardEntry(id: 'f1', name: 'db', hostId: 'nas', bindPort: 5433, destHost: 'db', destPort: 5432),
      ),
    );
    await shell.openFromMenu('forwards');
    await shell.tap('forwardSwitch-db');
    await shell.back();
    await shell.tap('placeConnections');
    await shell.tap('stopForward-db');
    expect(shell.shows('connectionForward-db'), isFalse);
    gate.complete();
    await shell.settle();
    await shell.tap('placeHosts');
    await shell.openFromMenu('forwards');
    expect(tester.widget<Switch>(shell.key('forwardSwitch-db')).value, isFalse);
    expect(tester.widget<Text>(shell.key('forwardStatus-db')).data, contains('Off'), reason: 'no late failure');
  });

  testWidgets('a forward that starts with the app keeps trying, and Connections says why it waits', (tester) async {
    final knownHosts = _HeldHosts();
    final shell = await Shell.start(
      tester,
      size: phone,
      hosts: [HostEntry(id: 'nas', name: 'NAS', host: 'nas.test', username: 'ops', password: testSecret())],
      connector: _NoSshConnector(null, knownHosts),
      rules: [
        const PortForwardEntry(
          id: 'f1',
          name: 'db',
          hostId: 'nas',
          bindPort: 5433,
          destHost: 'db',
          destPort: 5432,
          autoStart: true,
        ),
      ],
    );
    await shell.tap('placeConnections');
    final row = shell.key('connectionForward-db');
    expect(find.descendant(of: row, matching: find.textContaining('Reconnecting in')), findsOneWidget);
    expect(find.descendant(of: row, matching: find.textContaining('Could not reach the server')), findsOneWidget);
    expect(knownHosts.held, isNotEmpty, reason: 'its host key stays known while the vault is locked');
    await tester.runAsync(() => shell.vault.delete('f1'));
    await shell.settle();
    expect(shell.shows('connectionForward-db'), isFalse, reason: 'a rule deleted on another device ends here too');
    expect(knownHosts.held, isEmpty);
  });

  testWidgets('a database goes when another device deletes its host', (tester) async {
    final shell = await Shell.start(
      tester,
      entries: [
        DatabaseEntry(
          id: 'd1',
          hostId: 'alpha',
          kind: DatabaseKind.postgres,
          port: 5432,
          username: 'shop',
          password: testSecret(),
          database: 'shop',
        ),
      ],
    );
    expect(shell.vault.databasesOn('alpha'), hasLength(1));
    await tester.runAsync(() => shell.vault.delete('alpha'));
    await shell.settle();
    expect(shell.vault.databasesOn('alpha'), isEmpty);
  });

  group('rules that start with the app', () {
    const synced = PortForwardEntry(
      id: 'f1',
      name: 'db',
      hostId: 'nas',
      bindPort: 5433,
      destHost: 'db',
      destPort: 5432,
      autoStart: true,
    );
    const quiet = PortForwardEntry(id: 'f2', name: 'web', hostId: 'nas', bindPort: 8080, destHost: 'w', destPort: 80);
    List<HostEntry> hosts() => [
      for (final id in ['nas', 'lab'])
        HostEntry(id: id, name: id, host: '$id.test', username: 'ops', password: testSecret()),
    ];

    Future<Set<String>> startedWith(WidgetTester tester, DeviceSettings device) async {
      final shell = await Shell.start(
        tester,
        hosts: hosts(),
        rules: [synced, quiet],
        connector: _NoSshConnector(null, MemoryKnownHosts()),
        device: device,
      );
      await shell.tap('nav-forwards');
      return {
        for (final name in ['db', 'web'])
          if (tester.widget<Switch>(shell.key('forwardSwitch-$name')).value) name,
      };
    }

    testWidgets('go on after the update on a device that had them', (tester) async {
      expect(await startedWith(tester, const DeviceSettings()), {'db'});
    });

    testWidgets('are only the ones this device was told to start', (tester) async {
      expect(await startedWith(tester, const DeviceSettings(forwardsAtStart: {'f2'})), {'web'});
    });

    testWidgets('are none on a new device', (tester) async {
      expect(await startedWith(tester, const DeviceSettings(forwardsAtStart: {})), isEmpty);
    });

    testWidgets('are chosen in the editor for this device alone', (tester) async {
      final shell = await Shell.start(
        tester,
        hosts: hosts(),
        rules: [synced],
        connector: _NoSshConnector(null, MemoryKnownHosts()),
      );
      expect(shell.settings.value.forwardsAtStart, {'f1'});
      await shell.tap('nav-forwards');
      await shell.tap('forwardMenu-db');
      await shell.tap('editForward');
      await shell.tap('forwardAutoStart');
      await shell.settle(40);
      expect(shell.settings.value.forwardsAtStart, isEmpty);
      expect(shell.vault.forwards.single.autoStart, isTrue, reason: 'a device with an older version keeps it');
    });

    testWidgets('ask again when the vault locked before they were answered', (tester) async {
      final shell = await Shell.start(
        tester,
        hosts: const [HostEntry(id: 'nas', name: 'nas', host: 'nas.test', username: 'ops')],
        rules: const [synced],
        connector: _NoSshConnector(null, MemoryKnownHosts()),
      );
      expect(find.text('Cancel'), findsOneWidget);
      shell.vault.lock();
      await shell.settle();
      expect(find.text('Cancel'), findsNothing);
      await shell.unlock();
      expect(find.text('Cancel'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await shell.settle();
      expect(find.text('Cancel'), findsNothing);
    });

    testWidgets('ask their questions one after the other', (tester) async {
      final shell = await Shell.start(
        tester,
        hosts: const [
          HostEntry(id: 'nas', name: 'nas', host: 'nas.test', username: 'ops'),
          HostEntry(id: 'lab', name: 'lab', host: 'lab.test', username: 'ops'),
        ],
        rules: const [
          synced,
          PortForwardEntry(id: 'f2', name: 'web', hostId: 'lab', bindPort: 8080, destHost: 'w', destPort: 80),
        ],
        connector: _NoSshConnector(null, MemoryKnownHosts()),
        device: const DeviceSettings(forwardsAtStart: {'f1', 'f2'}),
      );
      expect(find.text('Cancel'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await shell.settle();
      expect(find.text('Cancel'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await shell.settle();
      expect(find.text('Cancel'), findsNothing);
    });
  });

  testWidgets('erasing the vault ends its sessions and the Android connection service', (tester) async {
    final calls = recordBackgroundCalls(tester);
    final shell = await Shell.start(tester, size: phone);
    await open(shell, 'alpha');
    expect([for (final call in calls) call.method], contains('show'));
    await shell.lock();
    await tester.runAsync(shell.vault.erase);
    await shell.settle();
    expect(shell.connector.last('alpha.test').closed, isTrue);
    expect(calls.last.method, 'hide');
    expect(shell.shows('startHere'), isTrue);

    await tester.runAsync(() => shell.vault.create(shell.secret));
    await shell.settle();
    await shell.tap('firstStepsDone');
    await shell.tap('placeConnections');
    expect(shell.shows('connection-0'), isFalse);
  });

  testWidgets('news of an update leaves a full screen session by itself', (tester) async {
    final shell = await Shell.start(
      tester,
      size: phone,
      updates: UpdateChecker(
        version: '1.3.0',
        releaseBuild: true,
        client: MockClient((_) async => http.Response('{"tag_name": "v1.4.0"}', 200)),
      ),
    );
    await open(shell, 'alpha');
    expect(find.text('Tildeck 1.4.0 is available.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await shell.settle();
    expect(find.text('Tildeck 1.4.0 is available.'), findsNothing);
  });

  testWidgets('files without a terminal keep the Android connection service running', (tester) async {
    final calls = recordBackgroundCalls(tester);
    final gate = Completer<void>();
    final shell = await Shell.start(
      tester,
      size: phone,
      hosts: [HostEntry(id: 'nas', name: 'NAS', host: 'nas.test', username: 'ops', password: testSecret())],
      connector: _NoSshConnector(gate.future),
    );
    await shell.tap('hostMenu-nas');
    await shell.tap('hostFiles');
    expect(calls.last.method, 'show');
    expect((calls.last.arguments as Map)['text'], 'NAS');
    gate.complete();
    await shell.settle();
    expect(calls.last.method, 'hide');
    expect(shell.shows('filesRetry'), isTrue);
  });

  ({Transfer transfer, FakeServer server}) sendFile(WidgetTester tester, {String name = 'a.txt', bool taken = false}) {
    final server = FakeServer({if (taken) '/home/deploy/$name': 'theirs'});
    if (!taken) server.writesWaitFor = Completer();
    final here = FakeLocalStore({'/me/$name': 'mine'});
    final center = TransferCenter.instance;
    addTearDown(() async {
      await center.cancelAll();
    });
    final transfer = center
        .copy([here.entries['/me/$name']!], from: here, to: server, folder: '/home/deploy', toLabel: 'ops@store')
        .single;
    return (transfer: transfer, server: server);
  }

  testWidgets('a transfer whose files are closed counts as a connection, and Disconnect all cuts it off', (
    tester,
  ) async {
    final calls = recordBackgroundCalls(tester);
    final shell = await Shell.start(tester, size: phone);
    await open(shell, 'alpha');
    await shell.back();
    final (:transfer, server: _) = sendFile(tester);
    await shell.settle();
    expect(calls.last.method, 'show');
    expect(calls.last.arguments, containsPair('title', '2 connections are open'));
    expect(calls.last.arguments, containsPair('text', 'alpha, ops@store'));

    expect(find.descendant(of: shell.key('placeConnections'), matching: find.text('2')), findsOneWidget);
    await shell.tap('placeConnections');
    expect(shell.shows('connection-0'), isTrue);
    await shell.tap('connectionTransfers-ops@store');
    expect(shell.shows('pauseTransfer-a.txt'), isTrue, reason: 'the list of transfers opened');
    await shell.back();

    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'tildeck/background',
      const StandardMethodCodec().encodeMethodCall(const MethodCall('disconnectAll')),
      (_) {},
    );
    await shell.settle();
    expect(transfer.state, TransferState.interrupted);
    expect(shell.connector.last('alpha.test').closed, isTrue);
    expect(calls.last.method, 'hide');
    expect(shell.shows('connectionTransfers-ops@store'), isFalse);
  });

  testWidgets('closing the window asks while only a transfer is running', (tester) async {
    final shell = await Shell.start(tester);
    sendFile(tester);
    await shell.settle();
    final response = tester.binding.handleRequestAppExit();
    await shell.settle();
    expect(find.textContaining('1 connection is open'), findsOneWidget);
    await shell.tap('keepOpen');
    expect(await response, AppExitResponse.cancel);
  });

  testWidgets('the app can be quit when its last commands cannot be saved', (tester) async {
    final shell = await Shell.start(tester, device: const DeviceSettings(confirmClose: false));
    await shell.tap('host-alpha');
    tester.widget<TerminalPanel>(find.byType(TerminalPanel)).session.onCommand!('uptime');
    await tester.runAsync(() async => Directory('${(await shell.vault.resolveFile()).path}.$pid.tmp').create());
    Object? answer;
    tester.binding.handleRequestAppExit().then((response) => answer = response, onError: (Object e) => answer = e);
    await shell.until(() => answer != null, 'the end');
    expect(answer, AppExitResponse.exit);
  });

  testWidgets('erasing the vault ends its transfers, and the next vault does not list them', (tester) async {
    final shell = await Shell.start(tester);
    final (:transfer, :server) = sendFile(tester);
    await shell.settle();
    await shell.lock();
    expect(transfer.state, TransferState.running);
    await tester.runAsync(shell.vault.erase);
    await shell.settle();
    expect(transfer.state, TransferState.cancelled);
    expect(server.namesIn('/home/deploy'), isEmpty);
    expect(TransferCenter.instance.transfers, isEmpty);
  });

  testWidgets('a question about a taken name waits for the unlock, and never shows over the lock screen', (
    tester,
  ) async {
    final shell = await Shell.start(
      tester,
      hosts: [HostEntry(id: 'nas', name: 'NAS', host: 'nas.test', username: 'ops', password: testSecret())],
      connector: _NoSshConnector(),
    );
    await tester.tap(shell.key('host-nas'), buttons: kSecondaryButton);
    await shell.settle();
    await shell.tap('hostFiles');
    await shell.lock();
    final (:transfer, server: _) = sendFile(tester, taken: true);
    await shell.settle();
    expect(transfer.question, isNotNull);
    expect(find.byType(ConflictDialog), findsNothing);
    await shell.unlock();
    expect(find.byType(ConflictDialog), findsOneWidget);
    await shell.tap('conflictSkip');
    expect(transfer.state, TransferState.skipped);
  });

  testWidgets('a files tab is named after the servers it shows, and follows their connections', (tester) async {
    final main = FakeServer(), other = FakeServer();
    main.online = false;
    final browser = FakeServerBrowser(main);
    final tab = FilesTab(browser, address: 'ops@nas', hostName: 'NAS', terminalTarget: () async => null);
    var told = 0;
    tab.changes.addListener(() => told++);
    expect((tab.title, tab.titleIsAddress, tab.state), ('NAS', false, SessionState.connecting));
    await browser.start();
    expect((tab.state, tab.failed), (SessionState.closed, true));

    final second = FakeServerBrowser(other)
      ..terminalTarget = () async => const ConnectionTarget(host: 'db', username: 'ops');
    browser.sides
      ..add((browser: FakeLocalBrowser(FakeLocalStore()), title: ''))
      ..add((browser: second, title: 'ops@db'));
    browser.openedChanged();
    expect((tab.title, tab.titleIsAddress, tab.state), ('ops@db', true, SessionState.connected));
    expect((await tab.terminalTarget())?.host, 'db', reason: 'the terminal opens on the server that is shown');
    told = 0;
    other.drop();
    expect(told, greaterThan(0));
    expect(tab.state, SessionState.closed);
    tab.dispose();
    expect(second.disposed, isTrue);
  });

  testWidgets('a message on the screen leaves when the vault locks', (tester) async {
    final shell = await Shell.start(tester);
    ScaffoldMessenger.of(
      tester.element(find.byType(Scaffold).first),
    ).showSnackBar(const SnackBar(content: Text('a message')));
    await tester.pump();
    expect(find.text('a message'), findsOneWidget);

    shell.vault.lock();
    await tester.pump();
    expect(find.text('a message'), findsNothing);
    await shell.settle();
  });
}

class _HeldHosts extends MemoryKnownHosts {
  final held = <Object>{};

  @override
  void hold(Object owner, Iterable<HostAddress> addresses) => held.add(owner);

  @override
  void release(Object owner) => held.remove(owner);
}

class _NoSshConnector extends FakeConnector {
  _NoSshConnector([this.after, KnownHosts? knownHosts]) : super(knownHosts: knownHosts);

  final Future<void>? after;

  @override
  Future<SSHClient> connect(
    ConnectionTarget target, {
    required HostKeyPrompt promptHostKey,
    LoginPrompt? askLogin,
    SignPrompt? askToSign = signWithoutAsking,
    void Function(SSHClient client)? onClient,
    void Function(String banner)? onBanner,
    ConnectionLog? log,
    bool askUser = true,
  }) async {
    await after;
    throw const ConnectException(ConnectProblem.unreachable);
  }
}
