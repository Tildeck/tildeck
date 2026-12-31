import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/copied_files.dart';
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/file_browser.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ui/file_actions.dart';
import 'package:tildeck/ui/files_page.dart';
import 'package:tildeck/ui/open_editors.dart';
import 'package:tildeck/ui/server_picker.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_files.dart';
import 'test_secrets.dart';

const _pixel = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

Finder byKey(String key) => find.byKey(ValueKey(key));

void main() {
  late FakeServer server;
  late FakeServerBrowser browser;
  late FakeLocalStore here;
  late FakeFilesPlatform platform;
  late TransferCenter center;
  late DeviceSettingsStore settings;

  setUp(() {
    server = FakeServer({'/home/deploy/notes.txt': 'hello'}, ['/home/deploy/logs']);
    browser = FakeServerBrowser(server);
    here = FakeLocalStore({'/me/report.txt': 'local report'});
    center = TransferCenter();
    settings = DeviceSettingsStore();
  });

  tearDown(() => browser.dispose());

  Future<void> open(
    WidgetTester tester, {
    required Size size,
    ServerPlaces? places,
    TargetPlatform? on,
    String locale = 'en',
  }) async {
    windowOf(tester, size);
    platform = FakeFilesPlatform(phone: size == phoneSize, downloads: here);
    await tester.pumpWidget(
      fakeApp(
        FilesPage(
          browser: browser,
          title: 'deploy@example.com',
          settings: settings,
          platform: platform,
          center: center,
          places: places,
          localBrowser: size == phoneSize ? null : FakeLocalBrowser(here),
        ),
        locale: locale,
        platform: on ?? (size == phoneSize ? TargetPlatform.android : TargetPlatform.windows),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Back closes an open menu of the files and stays with them', (tester) async {
    final left = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      left.add(call.method);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await open(tester, size: deskSize);
    for (final (menu, entry) in [('filesView', 'filesSort-name'), ('localPlaces', 'placeHome')]) {
      await tester.tap(byKey(menu));
      await tester.pumpAndSettle();
      expect(byKey(entry), findsOneWidget, reason: menu);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(byKey(entry), findsNothing, reason: menu);
      expect(left, isNot(contains('SystemNavigator.pop')), reason: menu);
    }
  });

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(byKey(key));
    await tester.pumpAndSettle();
  }

  Future<void> menu(WidgetTester tester, String entry, String action) async {
    await tap(tester, entry);
    await tap(tester, 'action-$action');
  }

  Future<PersonalVault> openVault(WidgetTester tester) async {
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-files-ui')))!;
    addTearDown(() => dir.delete(recursive: true));
    return (await tester.runAsync(() async {
      final vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/v.json'));
      await vault.load();
      await vault.create(testSecret());
      await vault.put(
        HostEntry(id: 'h', name: 'Database', host: 'db.example.com', username: 'ops', password: testSecret()),
      );
      return vault;
    }))!;
  }

  group('on a phone', () {
    testWidgets('folders and files open, files and folders upload, and downloads stay in the list', (tester) async {
      await open(tester, size: phoneSize);
      expect(find.text('/home/deploy'), findsOneWidget);
      await tap(tester, 'entry-logs');
      expect(find.text('/home/deploy/logs'), findsOneWidget);
      expect(find.text('This folder is empty.'), findsOneWidget);
      await tap(tester, 'filesUp');

      await menu(tester, 'entryMenu-notes.txt', 'download');
      expect(here.textOf('/me/notes.txt'), 'hello');
      expect(byKey('transferStrip'), findsOneWidget);

      here
        ..addFile('/me/script.sh', 'echo hi')
        ..addFile('/me/site/index.html', '<p>');
      platform
        ..chosenFiles = (store: here, entries: [here.entries['/me/script.sh']!])
        ..chosenFolder = (store: here, entries: [here.entries['/me/site']!]);
      await tap(tester, 'filesUpload');
      await tap(tester, 'filesUploadFiles');
      await tap(tester, 'filesUpload');
      await tap(tester, 'filesUploadFolder');
      expect(server.textOf('/home/deploy/script.sh'), 'echo hi');
      expect(server.textOf('/home/deploy/site/index.html'), '<p>');
      expect(byKey('entry-site'), findsOneWidget, reason: 'the open folder shows what arrived');
    });

    testWidgets('rename, permissions, copy the path, and delete after asking', (tester) async {
      String? clipboard;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') clipboard = (call.arguments as Map)['text'] as String;
        return null;
      });
      await open(tester, size: phoneSize);

      await menu(tester, 'entryMenu-notes.txt', 'rename');
      final field = tester.widget<TextField>(byKey('folderName'));
      expect(field.controller!.text, 'notes.txt');
      expect(field.controller!.selection, const TextSelection(baseOffset: 0, extentOffset: 5));
      await tester.enterText(byKey('folderName'), 'todo.txt');
      await tap(tester, 'nameDialogOk');
      expect(server.namesIn('/home/deploy'), ['logs', 'todo.txt']);

      await menu(tester, 'entryMenu-todo.txt', 'permissions');
      expect(find.text('644  rw-r--r--'), findsOneWidget);
      await tap(tester, 'permission-4');
      expect(find.text('664  rw-rw-r--'), findsOneWidget);
      await tap(tester, 'savePermissions');
      expect(server.modes['/home/deploy/todo.txt'], 0x1b4);

      await menu(tester, 'entryMenu-todo.txt', 'copyPath');
      expect(clipboard, '/home/deploy/todo.txt');

      await menu(tester, 'entryMenu-logs', 'delete');
      expect(find.textContaining('and everything in it'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(server.namesIn('/home/deploy'), contains('logs'));
      await menu(tester, 'entryMenu-logs', 'delete');
      await tap(tester, 'confirmDelete');
      expect(server.namesIn('/home/deploy'), ['todo.txt']);
    });

    testWidgets('a long press selects several, which download or are deleted together', (tester) async {
      server.addFile('/home/deploy/logs/today.log', 'log');
      await open(tester, size: phoneSize);
      await tester.longPress(byKey('entry-logs'));
      await tester.pumpAndSettle();
      await tap(tester, 'entry-notes.txt');
      expect(browser.path, '/home/deploy', reason: 'while selecting, a tap selects');
      expect(find.text('2 selected'), findsOneWidget);
      await tap(tester, 'selectionDownload');
      expect(here.textOf('/me/notes.txt'), 'hello');
      expect(here.textOf('/me/logs/today.log'), 'log');
      expect(find.text('2 selected'), findsNothing);

      await tester.longPress(byKey('entry-logs'));
      await tester.pumpAndSettle();
      await tap(tester, 'selectionAll');
      await tap(tester, 'selectionDelete');
      expect(find.textContaining('2 items will be deleted'), findsOneWidget);
      await tap(tester, 'confirmDelete');
      expect(server.namesIn('/home/deploy'), isEmpty);
    });

    testWidgets('the icons of the menu for the selected files stand out from it', (tester) async {
      await open(tester, size: phoneSize);
      await tester.longPress(byKey('entry-notes.txt'));
      await tester.pumpAndSettle();
      await tap(tester, 'selectionMore');
      final icon = tester.widget<RichText>(
        find.descendant(of: byKey('action-edit'), matching: find.byType(RichText)).first,
      );
      expect(icon.text.style!.color!.computeLuminance(), lessThan(0.2), reason: 'the menu is white');
    });

    testWidgets('a running transfer is paused, resumed and cancelled from the list', (tester) async {
      server
        ..addFile('/home/deploy/backup.tar', 'x' * 5000)
        ..pieceSize = 1000;
      await open(tester, size: phoneSize);
      here
        ..writesWaitFor = Completer()
        ..writesUntilGate = 1;
      await tap(tester, 'entryMenu-backup.tar');
      await tester.tap(byKey('action-download'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(byKey('transferStrip'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      final transfer = center.transfers.single;
      expect((transfer.state, transfer.done), (TransferState.running, 1000));
      await tap(tester, 'pauseTransfer-backup.tar');
      expect(transfer.state, TransferState.paused);
      here
        ..writesWaitFor = Completer()
        ..writesUntilGate = 1;
      await tester.tap(byKey('resumeTransfer-backup.tar'));
      await tester.pump();
      expect(transfer.state, TransferState.running);
      await tap(tester, 'cancelTransfer-backup.tar');
      expect(transfer.state, TransferState.cancelled);
      expect(here.namesIn('/me'), ['report.txt']);
    });

    testWidgets('a picture and a text show without being saved; what has no view offers a download', (tester) async {
      server
        ..addBytes('/home/deploy/logo.png', base64Decode(_pixel))
        ..addFile('/home/deploy/backup.zip', 'PK');
      await open(tester, size: phoneSize);
      await tap(tester, 'entry-logo.png');
      expect(byKey('imagePreview'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tap(tester, 'entry-notes.txt');
      expect(byKey('editorText'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(center.transfers, isEmpty);

      await tap(tester, 'entry-backup.zip');
      expect(find.textContaining('backup.zip'), findsWidgets);
      await tap(tester, 'downloadInstead');
      expect(here.textOf('/me/backup.zip'), 'PK');
    });

    for (final (what, picture, shownSide) in [
      ('a small picture', base64Decode(_pixel), 1),
      ('a large ordinary JPEG', _jpeg(5000), 2048),
      ('a large ordinary WebP', Uint8List.fromList(zlib.decode(base64Decode(_lossyWebp))), 2048),
      ('a large PNG', _pngHeader(5000), null),
      ('a large progressive JPEG', _jpeg(5000, frame: 0xc2), null),
      ('a large JPEG with one color in each scan', _jpeg(5000, colors: 3), null),
      ('a large JPEG with a filler that hides its kind', _jpeg(5000, filler: true), null),
      ('a large ordinary WebP with a color profile', _withColorProfile(zlib.decode(base64Decode(_lossyWebp))), 2048),
      ('a large lossless WebP', base64Decode(_losslessWebp), null),
      ('an animation of 3000 by 3000 pixels', base64Decode(_animatedWebp), null),
    ]) {
      testWidgets('$what ${shownSide == null ? 'is offered as a download' : 'shows, at most 2048 pixels wide'}', (
        tester,
      ) async {
        server.addBytes('/home/deploy/logo.png', picture);
        await open(tester, size: phoneSize);
        await tap(tester, 'entry-logo.png');
        final shown = find.byWidgetPredicate((widget) => widget is RawImage && widget.image != null);
        final refused = find.text('Too large to open here. Download it instead.');
        for (var i = 0; i < 1000 && shown.evaluate().isEmpty && refused.evaluate().isEmpty; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump();
        }
        expect(shown.evaluate().map((image) => (image.widget as RawImage).image!.width), [?shownSide]);
        expect(refused, shownSide == null ? findsOneWidget : findsNothing);
        expect(byKey('previewDownload'), findsOneWidget);
      });
    }

    testWidgets('the first connection that fails can be tried again', (tester) async {
      server.online = false;
      await open(tester, size: phoneSize);
      expect(byKey('filesProblem'), findsOneWidget);
      server.online = true;
      await tap(tester, 'filesRetry');
      expect(byKey('entry-notes.txt'), findsOneWidget);
    });

    testWidgets('typing filters the list, and going back ends the filter first', (tester) async {
      await open(tester, size: phoneSize);
      await tap(tester, 'filesStartFilter');
      await tester.enterText(byKey('filesFilter'), 'NOT');
      await tester.pumpAndSettle();
      expect(byKey('entry-notes.txt'), findsOneWidget);
      expect(byKey('entry-logs'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(byKey('entry-logs'), findsOneWidget);
    });
  });

  group('on the desktop', () {
    Future<void> click(WidgetTester tester, String key, {int buttons = kPrimaryButton}) async {
      await tester.tap(byKey(key), kind: PointerDeviceKind.mouse, buttons: buttons);
      await tester.pump();
    }

    testWidgets('a click, Shift and Ctrl select; F2, Delete, sorting and a double-click work as in a file manager', (
      tester,
    ) async {
      await open(tester, size: deskSize);
      await click(tester, 'row-logs');
      await tester.pump();
      expect(find.textContaining('1 selected'), findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await click(tester, 'row-notes.txt');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(find.textContaining('2 selected'), findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await click(tester, 'row-logs');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(find.textContaining('1 selected'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.f2);
      await tester.pumpAndSettle();
      await tester.enterText(byKey('folderName'), 'todo.txt');
      await tap(tester, 'nameDialogOk');
      expect(server.namesIn('/home/deploy'), ['logs', 'todo.txt']);
      await click(tester, 'row-todo.txt');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      await tap(tester, 'confirmDelete');
      expect(server.namesIn('/home/deploy'), ['logs']);

      await tester.tap(byKey('sort-remote-size'));
      await tester.pump();
      expect(browser.sortBy, SortBy.size);
      await click(tester, 'row-logs');
      await tester.pump(const Duration(milliseconds: 50));
      await click(tester, 'row-logs');
      await tester.pumpAndSettle();
      expect(browser.path, '/home/deploy/logs');
    });

    testWidgets('the arrow keys move, Enter opens, Backspace goes up, and letters filter', (tester) async {
      await open(tester, size: deskSize);
      await click(tester, 'row-logs');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(browser.path, '/home/deploy/logs');
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();
      expect(browser.path, '/home/deploy');
      expect(find.textContaining('1 selected'), findsOneWidget, reason: 'on the folder it came from');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(byKey('editorText'), findsOneWidget, reason: 'the file below it opened');
      await tap(tester, 'closeEditor-notes.txt');

      await click(tester, 'row-notes.txt');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
      await tester.pumpAndSettle();
      expect(byKey('row-notes.txt'), findsNothing);
      expect(byKey('row-logs'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(byKey('row-notes.txt'), findsOneWidget);
    });

    testWidgets('a right-click and the button on each row offer the same actions', (tester) async {
      await open(tester, size: deskSize);
      await click(tester, 'row-notes.txt', buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      for (final action in ['open', 'edit', 'openDefault', 'openWith', 'copyOver', 'download', 'rename', 'delete']) {
        expect(byKey('action-$action'), findsOneWidget, reason: action);
      }
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await menu(tester, 'rowMenu-notes.txt', 'copyOver');
      expect(here.textOf('/me/notes.txt'), 'hello');
    });

    Future<void> drag(WidgetTester tester, Finder from, Finder to, {PointerDeviceKind? kind}) async {
      final gesture = await tester.startGesture(tester.getCenter(from), kind: kind ?? PointerDeviceKind.mouse);
      if (kind == PointerDeviceKind.touch) await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await gesture.moveBy(const Offset(0, 12));
      await tester.pump();
      await gesture.moveTo(tester.getCenter(to));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
    }

    testWidgets('dragging copies either way, onto the open folder or a folder in it', (tester) async {
      await open(tester, size: deskSize);
      await drag(tester, byKey('local-row-report.txt'), byKey('row-logs'));
      expect(server.textOf('/home/deploy/logs/report.txt'), 'local report');
      await drag(tester, byKey('row-notes.txt'), byKey('filesTable-local'));
      expect(here.textOf('/me/notes.txt'), 'hello');
      expect(byKey('local-row-notes.txt'), findsOneWidget);
    });

    testWidgets('a finger scrolls, taps to open, selects by a long press, and drags after one', (tester) async {
      for (var i = 0; i < 60; i++) {
        server.addFile('/home/deploy/z${'$i'.padLeft(2, '0')}.txt', '$i');
      }
      await open(tester, size: deskSize, on: TargetPlatform.android);
      final table = tester.widget<ListView>(byKey('filesTable-remote'));
      await tester.drag(byKey('filesTable-remote'), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(table.controller!.offset, greaterThan(200), reason: 'moving a finger scrolls');
      expect(center.transfers, isEmpty);
      table.controller!.jumpTo(0);
      await tester.pumpAndSettle();

      await tester.longPress(byKey('row-notes.txt'));
      await tester.pumpAndSettle();
      expect(find.textContaining('1 selected'), findsOneWidget);
      await tester.tap(byKey('row-logs'));
      await tester.pumpAndSettle();
      expect(find.textContaining('2 selected'), findsOneWidget);
      await tester.tap(byKey('row-logs'));
      await tester.tap(byKey('row-notes.txt'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('row-logs'));
      await tester.pumpAndSettle();
      expect(browser.path, '/home/deploy/logs');
      await tap(tester, 'filesUp');
      await tap(tester, 'filesView');
      await tap(tester, 'filesSelectAll');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      await drag(tester, byKey('row-notes.txt'), byKey('filesTable-local'), kind: PointerDeviceKind.touch);
      expect(here.textOf('/me/notes.txt'), 'hello');
    });

    testWidgets('a script opens in a chosen editor, never in what would run it; a pipe is not opened at all', (
      tester,
    ) async {
      server
        ..addFile('/home/deploy/deploy.sh', 'echo hi')
        ..addPipe('/home/deploy/control');
      await open(tester, size: deskSize);
      await tap(tester, 'rowMenu-deploy.sh');
      expect(byKey('action-openWith'), findsOneWidget);
      expect(byKey('action-openDefault'), findsNothing);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      await tap(tester, 'rowMenu-control');
      for (final action in ['open', 'edit', 'openWith', 'openDefault']) {
        expect(byKey('action-$action'), findsNothing, reason: action);
      }
      expect(byKey('action-delete'), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await click(tester, 'row-control');
      await tester.pump(const Duration(milliseconds: 50));
      await click(tester, 'row-control');
      await tester.pumpAndSettle();
      expect(find.textContaining('not a file'), findsOneWidget);
    });

    testWidgets('deleting a folder shows how far it is, and Stop keeps the rest', (tester) async {
      for (var i = 0; i < 40; i++) {
        server.addFile('/home/deploy/logs/$i.log', '$i');
      }
      final gate = server.removalsWaitFor = Completer();
      await open(tester, size: deskSize);
      await tap(tester, 'rowMenu-logs');
      await tap(tester, 'action-delete');
      await tester.tap(byKey('confirmDelete'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Deleted 0 of 41'), findsOneWidget);
      await tester.tap(byKey('stopDeleting'));
      gate.complete();
      await tester.pumpAndSettle();
      expect(byKey('deletionProgress'), findsNothing);
      final left = server.namesIn('/home/deploy/logs').length;
      expect(left, inExclusiveRange(0, 40));
      expect(browser.problem, isNull);
    });

    testWidgets('a large file on its way to a program shows how much arrived, and can be given up', (tester) async {
      final copies = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-copies')))!;
      addTearDown(() => copies.delete(recursive: true));
      server
        ..addFile('/home/deploy/film.mkv', 'x' * 4096)
        ..readsWaitFor = Completer();
      await open(tester, size: deskSize);
      platform.copies = copies;
      await tap(tester, 'rowMenu-film.mkv');
      await tester.tap(byKey('action-openDefault'));
      await waitFor(tester, () => browser.opened.singleOrNull?.arrived == 1024);
      await tester.pump();
      expect(find.textContaining('Opening a copy'), findsOneWidget);
      await tester.tap(byKey('copyClose-film.mkv'));
      await waitFor(tester, () => browser.opened.isEmpty);
      expect(platform.did, isEmpty);
      server.readsWaitFor!.complete();
      await waitFor(tester, () => Directory('${copies.path}/tildeck-open-files').listSync().isEmpty);
    });

    testWidgets('the sides swap, and one side alone and the width of each are remembered', (tester) async {
      await open(tester, size: deskSize);
      double left(String key) => tester.getTopLeft(byKey(key)).dx;
      expect(left('localPane'), lessThan(left('serverPane')));
      await tap(tester, 'swapSides');
      expect(left('localPane'), greaterThan(left('serverPane')));

      await tester.drag(byKey('filesDivider'), const Offset(200, 0), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(settings.value.filesSplit, greaterThan(0.6));
      expect(tester.getSize(byKey('serverPane')).width, greaterThan(tester.getSize(byKey('localPane')).width));

      await tap(tester, 'toggleTwoPanes');
      expect(byKey('localPane'), findsNothing);
      expect(settings.value.filesOnePane, isTrue);
      await tap(tester, 'toggleTwoPanes');
      expect(byKey('localPane'), findsOneWidget);
    });

    testWidgets('a folder asked for from outside comes in front of an open editor and of the other side', (
      tester,
    ) async {
      await open(tester, size: deskSize);
      await tester.tap(byKey('row-notes.txt'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tap(tester, 'action-edit');
      final page = tester.state<FilesPageState>(find.byType(FilesPage));
      expect(page.stepsBack, isTrue, reason: 'the editor is in front');
      page.showFolder('/home/deploy/logs');
      await tester.pumpAndSettle();
      expect(page.stepsBack, isFalse);
      expect(browser.path, '/home/deploy/logs');
      expect(byKey('openEditor-notes.txt'), findsOneWidget, reason: 'the file stays open');

      await tester.tapAt(tester.getCenter(byKey('localPane')));
      await tester.pumpAndSettle();
      await tap(tester, 'toggleTwoPanes');
      expect(byKey('serverPane'), findsNothing);
      page.showFolder('/home/deploy');
      await tester.pumpAndSettle();
      expect(byKey('serverPane'), findsOneWidget);
      expect(byKey('row-notes.txt'), findsOneWidget);
    });

    testWidgets('files from the system land in the folder they are dropped on', (tester) async {
      final dropped = (await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('tildeck-drop');
        return File('${dir.path}/dropped.txt').writeAsString('from outside');
      }))!;
      addTearDown(() => dropped.parent.delete(recursive: true));
      await open(tester, size: deskSize);

      Future<void> send(String method, Object arguments) => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'desktop_drop',
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)),
        (_) {},
      );
      final at = tester.getCenter(byKey('row-logs'));
      await send('entered', [at.dx, at.dy]);
      await send('updated', [at.dx, at.dy]);
      await tester.pump();
      await send('performOperation', [dropped.path]);
      await waitFor(tester, () => center.transfers.singleOrNull?.state == TransferState.done);
      expect(server.textOf('/home/deploy/logs/dropped.txt'), 'from outside');
    });

    testWidgets('a taken name asks: what is there, what comes, and one answer for the rest', (tester) async {
      here
        ..addFile('/me/a.txt', 'new a')
        ..addFile('/me/b.txt', 'new b');
      server
        ..addFile('/home/deploy/a.txt', 'old a')
        ..addFile('/home/deploy/b.txt', 'old b');
      await open(tester, size: deskSize);
      await click(tester, 'local-row-a.txt');
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await click(tester, 'local-row-b.txt');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      await tester.tap(byKey('localCopyOver'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(byKey('conflictDialog'), findsOneWidget);
      await tester.tap(byKey('conflictForRest'));
      await tester.pump();
      await tap(tester, 'conflictReplace');
      expect(byKey('conflictDialog'), findsNothing);
      expect((server.textOf('/home/deploy/a.txt'), server.textOf('/home/deploy/b.txt')), ('new a', 'new b'));
    });

    testWidgets('one file alone has no rest to answer for', (tester) async {
      here.addFile('/me/a.txt', 'new a');
      server.addFile('/home/deploy/a.txt', 'old a');
      await open(tester, size: deskSize);
      await click(tester, 'local-row-a.txt');
      await tester.pump();
      await tester.tap(byKey('localCopyOver'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(byKey('conflictDialog'), findsOneWidget);
      expect(byKey('conflictForRest'), findsNothing);
      await tap(tester, 'conflictSkip');
    });

    testWidgets('a question left open waits in the list, where it can be answered', (tester) async {
      here.addFile('/me/notes.txt', 'mine');
      await open(tester, size: deskSize);
      await click(tester, 'local-row-notes.txt');
      await tester.pump();
      await tester.tap(byKey('localCopyOver'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tapAt(const Offset(5, 5));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(byKey('conflictDialog'), findsNothing);
      expect(server.textOf('/home/deploy/notes.txt'), 'hello');
      await tester.tap(byKey('answerTransfer-notes.txt'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tap(tester, 'conflictSkip');
      expect(center.transfers.single.state, TransferState.skipped);
    });

    testWidgets('a dropped connection says so, keeps the folder, and Reconnect goes on there', (tester) async {
      await open(tester, size: deskSize);
      await browser.goTo('logs');
      await tester.pumpAndSettle();
      server.drop();
      await tester.pumpAndSettle();
      expect(byKey('filesProblem'), findsOneWidget);
      server
        ..online = true
        ..addFile('/home/deploy/logs/new.log', 'n');
      await tap(tester, 'filesReconnect');
      expect(byKey('filesProblem'), findsNothing);
      expect(byKey('row-new.log'), findsOneWidget);
    });

    testWidgets('a path is typed over the steps, and each step opens', (tester) async {
      server.addFile('/srv/www/index.html', '<p>');
      await open(tester, size: deskSize);
      await tap(tester, 'filesGoTo');
      await tester.enterText(byKey('filesPathInput'), '/srv/www');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(browser.path, '/srv/www');
      expect(byKey('row-index.html'), findsOneWidget);
      await tap(tester, 'filesCrumb-1');
      expect(browser.path, '/srv');
    });

    testWidgets('a side shows another server, signed in or saved, and files copy between the two', (tester) async {
      final other = FakeServer({'/home/deploy/dump.sql': 'select'});
      final vault = await openVault(tester);
      final places = ServerPlaces(
        vault: vault,
        browse: (_) => filesOver((_, {required attended}) => throw const ConnectException(ConnectProblem.unreachable)),
        open: () => [(label: 'ops@db', files: () => FakeServerBrowser(other))],
      );
      await open(tester, size: deskSize, places: places);
      await tap(tester, 'localSource');
      await tap(tester, 'source-open-ops@db');
      expect(byKey('localPane'), findsNothing);
      expect(browser.shownNames('my server'), ['ops@db', 'my server']);
      await menu(tester, 'rowMenu-dump.sql', 'copyOver');
      expect(server.textOf('/home/deploy/dump.sql'), 'select');
      expect(center.transfers.single.direction, TransferDirection.copy);

      await tester.tap(byKey('filesSource').first);
      await tester.pumpAndSettle();
      await tap(tester, 'source-other');
      await tap(tester, 'copyTarget-Database');
      expect(byKey('filesRetry'), findsOneWidget, reason: 'the saved server did not answer');
      await tester.tap(byKey('filesSource').first);
      await tester.pumpAndSettle();
      await tester.tap(byKey('source-local'));
      await waitFor(tester, () => byKey('localStatus').evaluate().isNotEmpty);

      await tap(tester, 'otherServer');
      await tap(tester, 'copyTarget-Database');
      expect(byKey('localPane'), findsNothing);
      expect(browser.shownNames('my server'), hasLength(2));
    });

    testWidgets('files copied on one server are pasted on another, for as long as their files are open', (
      tester,
    ) async {
      final other = FakeServer({'/home/deploy/dump.sql': 'select', '/home/deploy/db/log.txt': 'log'});
      final from = FakeServerBrowser(other);
      await open(tester, size: deskSize);
      expect(byKey('filesPaste'), findsNothing);
      await tester.runAsync(from.start);
      center.copied.value = CopiedFiles((browser: from, title: 'ops@db'), from.entries);
      await tester.pumpAndSettle();
      await tap(tester, 'filesPaste');
      expect(server.textOf('/home/deploy/dump.sql'), 'select');
      expect(server.textOf('/home/deploy/db/log.txt'), 'log');
      expect(center.transfers.first.fromLabel, 'ops@db');

      await click(tester, 'row-notes.txt');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(center.copied.value!.entries.single.name, 'notes.txt');
      await tester.runAsync(() => browser.open('/home/deploy/db'));
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(server.namesIn('/home/deploy/db'), ['log.txt', 'notes.txt']);

      center.copied.value = CopiedFiles((browser: from, title: 'ops@db'), from.entries);
      await tester.pumpAndSettle();
      from.dispose();
      await tap(tester, 'filesPaste');
      expect(byKey('filesPaste'), findsNothing);
      expect(find.byType(SnackBar), findsOneWidget);
    });

    testWidgets('the folder to copy into can be typed or taken from the favourites', (tester) async {
      final vault = await openVault(tester);
      final other = FakeServer({'/srv/backups/old.sql': 'old', '/srv/deep/er/x': 'x'});
      final target = FakeServerBrowser(other);
      await tester.runAsync(
        () => vault.put(const FavoriteFolderEntry(id: 'v1', server: 'my server', path: '/srv/deep/er')),
      );
      final places = ServerPlaces(vault: vault, browse: (_) => throw UnimplementedError());
      await open(tester, size: phoneSize, places: places);
      final page = tester.state(find.byType(FilesPage));
      final actions = FileActions(
        page,
        settings: settings,
        platform: platform,
        center: center,
        editors: OpenEditors(),
        places: places,
      );
      final chosen = Navigator.of(page.context).push<String>(
        MaterialPageRoute(
          builder: (_) => FolderChooser(side: (browser: target, title: 'my server'), actions: actions),
        ),
      );
      await tester.pumpAndSettle();
      await tap(tester, 'filesPlaces');
      await tap(tester, 'place-favorite-/srv/deep/er');
      expect(target.path, '/srv/deep/er');
      await tap(tester, 'filesGoTo');
      await tester.enterText(find.byType(TextField).last, '/srv/backups');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(target.path, '/srv/backups');
      await tap(tester, 'chooseThisFolder');
      expect(await chosen, '/srv/backups');
      target.dispose();
    });

    testWidgets('a file opens in an editor in a terminal on the same server', (tester) async {
      final vault = await openVault(tester);
      final ran = <(String, String)>[];
      final places = ServerPlaces(
        vault: vault,
        browse: (_) => throw UnimplementedError(),
        runInTerminal: (target, command) async => ran.add((target.host, command)),
      );
      server.addFile("/home/deploy/it's.conf", 'x');
      await open(tester, size: deskSize, places: places);
      await tap(tester, 'rowMenu-notes.txt');
      expect(byKey('action-editTerminal'), findsNothing, reason: 'no terminal opens on this server');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      browser.terminalTarget = () async => const ConnectionTarget(host: 'db', username: 'ops');
      await settings.update(settings.value.copyWith(terminalEditor: () => 'nano -l'));
      await tester.pumpAndSettle();
      await menu(tester, "rowMenu-it's.conf", 'editTerminal');
      await tap(tester, 'rowMenu-logs');
      expect(byKey('action-editTerminal'), findsNothing);
      expect(ran, [('db', r"nano -l '/home/deploy/it'\''s.conf'")]);
    });

    testWidgets('a folder kept as a favourite is one click away, and belongs to its server', (tester) async {
      final vault = await openVault(tester);
      final places = ServerPlaces(vault: vault, browse: (_) => throw UnimplementedError());
      await open(tester, size: deskSize, places: places);
      await browser.goTo('logs');
      await tester.pumpAndSettle();
      await tap(tester, 'filesPlaces');
      await tester.tap(byKey('toggleFavorite'));
      await waitFor(tester, () => vault.favoriteFolders('deploy@example.com').isNotEmpty);
      await tester.pumpAndSettle();
      expect(vault.favoriteFolders('ops@db'), isEmpty);
      await browser.start();
      await tester.pumpAndSettle();
      await tap(tester, 'filesPlaces');
      await tap(tester, 'place-favorite-/home/deploy/logs');
      expect(browser.path, '/home/deploy/logs');
      await tap(tester, 'filesPlaces');
      await tester.tap(byKey('toggleFavorite'));
      await waitFor(tester, () => vault.favoriteFolders('deploy@example.com').isEmpty);
    });

    testWidgets('a file opens in its program, each save goes back, and the program is kept for its kind', (
      tester,
    ) async {
      final copies = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-open')))!;
      addTearDown(() => copies.delete(recursive: true));
      await open(tester, size: deskSize);
      platform
        ..copies = copies
        ..program = r'C:\Editor\editor.exe';
      await tap(tester, 'rowMenu-notes.txt');
      await tester.tap(byKey('action-openWith'));
      await waitFor(tester, () => platform.did.isNotEmpty);
      expect(settings.value.openWith, {'txt': r'C:\Editor\editor.exe'});
      expect(platform.did.single, endsWith(r'notes.txt in C:\Editor\editor.exe'));
      expect(byKey('openedCopy-notes.txt'), findsOneWidget);

      final copy = browser.opened.single;
      await tester.runAsync(() => copy.file.writeAsString('hello, edited there'));
      await tester.runAsync(copy.check);
      await tester.pump();
      expect(server.textOf('/home/deploy/notes.txt'), 'hello, edited there');

      server.addFile('/home/deploy/notes.txt', 'changed by someone else');
      await tester.runAsync(() => copy.file.writeAsString('edited again'));
      await tester.runAsync(copy.check);
      await tester.pump();
      expect(server.textOf('/home/deploy/notes.txt'), 'changed by someone else');
      await tester.runAsync(() async => tester.tap(byKey('copyReplace-notes.txt')));
      await waitFor(tester, () => server.textOf('/home/deploy/notes.txt') == 'edited again');

      await tester.runAsync(() async => tester.tap(byKey('copyClose-notes.txt')));
      await waitFor(tester, () => copies.listSync(recursive: true).whereType<File>().isEmpty);
      await tester.pump();
      expect(byKey('openedCopy-notes.txt'), findsNothing);
    });

    testWidgets('a file without an extension keeps its program, and a program used before is offered', (tester) async {
      final copies = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-open')))!;
      addTearDown(() => copies.delete(recursive: true));
      server.addFile('/home/deploy/Dockerfile', 'FROM scratch');
      await open(tester, size: deskSize);
      platform
        ..copies = copies
        ..program = '/apps/code.exe';
      await tap(tester, 'rowMenu-Dockerfile');
      await tester.tap(byKey('action-openWith'));
      await waitFor(tester, () => platform.did.isNotEmpty);
      expect(platform.did.single, endsWith('Dockerfile in /apps/code.exe'));

      platform.did.clear();
      await click(tester, 'row-Dockerfile');
      await tester.pump(const Duration(milliseconds: 50));
      await click(tester, 'row-Dockerfile');
      await waitFor(tester, () => platform.did.isNotEmpty);
      expect(platform.did.single, endsWith('Dockerfile in /apps/code.exe'));

      platform.did.clear();
      await tap(tester, 'rowMenu-notes.txt');
      await tap(tester, 'action-openWith');
      expect(find.text('code'), findsOneWidget);
      expect(byKey('anotherProgram'), findsOneWidget);
      await tester.tap(byKey('usedProgram-/apps/code.exe'));
      await waitFor(tester, () => platform.did.isNotEmpty);
      expect(platform.did.single, endsWith('notes.txt in /apps/code.exe'));
      expect(settings.value.openWith, {'/dockerfile': '/apps/code.exe', 'txt': '/apps/code.exe'});
      browser.dispose();
      browser = FakeServerBrowser(server);
    });

    testWidgets('text files open in the editor chosen for them, unless their kind has its own program', (tester) async {
      final copies = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-open')))!;
      addTearDown(() => copies.delete(recursive: true));
      server
        ..addFile('/home/deploy/.bashrc', 'alias')
        ..addFile('/home/deploy/run.log', 'log');
      await settings.update(
        const DeviceSettings(
          textEditor: '/apps/code.exe',
          openWith: {'log': '/apps/less.exe'},
          filesView: FolderView(showHidden: true),
        ),
      );
      await open(tester, size: deskSize);
      platform.copies = copies;
      for (final (name, program) in [('.bashrc', 'code'), ('run.log', 'less')]) {
        platform.did.clear();
        await click(tester, 'row-$name');
        await tester.pump(const Duration(milliseconds: 50));
        await click(tester, 'row-$name');
        await waitFor(tester, () => platform.did.isNotEmpty);
        expect(platform.did.single, endsWith('$name in /apps/$program.exe'));
      }
      browser.dispose();
      browser = FakeServerBrowser(server);
    });

    testWidgets('hidden files and the order stay as they were chosen, for the next files too', (tester) async {
      server.addFile('/home/deploy/.env', 'x' * 9);
      here.entries['/me/AppData'] = RemoteEntry(
        name: 'AppData',
        path: '/me/AppData',
        isDirectory: true,
        isLink: false,
        markedHidden: true,
      );
      await open(tester, size: deskSize);
      expect(byKey('row-.env'), findsNothing);
      expect(byKey('local-row-AppData'), findsNothing);
      await tap(tester, 'filesView');
      await tap(tester, 'filesShowHidden');
      await tap(tester, 'sort-remote-size');
      expect(byKey('row-.env'), findsOneWidget);
      expect(byKey('local-row-AppData'), findsNothing, reason: 'the other side keeps its own view');
      await tap(tester, 'sort-local-size');

      await tester.pumpWidget(const SizedBox());
      browser.dispose();
      browser = FakeServerBrowser(server);
      await open(tester, size: deskSize);
      expect(browser.view, const FolderView(showHidden: true, sortBy: SortBy.size));
      expect(byKey('row-.env'), findsOneWidget);
      expect(byKey('local-row-AppData'), findsOneWidget);
    });
  });
}

const _lossyWebp =
    'eNrtybFKQgEAQNEnLjo52CaETYFfkEMYhoJLiIPOhYsQDS0OErr53ARH9RcaHEIICppqcxUHERqTnGqIzH7C7dzpwqmUisWr+yCoFfLlavkkXf3/2fBgHMmEyTCZ+93+tZ8fp5N0LLrJ9Ro3q+Zl6iz+EV1ej7pP82zibnJ7+FN/P/16e22tB/3vxfHR58PFOcYYY4wxxhhjjDHGGGOMMcYYY4wxxhhjjDHGGGOMMcYYY4wxxhhjjDHGGGOMMcYYY4wxxhhjjDHGGGOMMcYYY4wxxhhjjDHGGGOMMcYYY4wxxhhjjDHGGGOMMcYYY4wxxhhjjDHGeK/80gkkSZK0z3Yio2bF';

const _losslessWebp = 'UklGRh4AAABXRUJQVlA4TBEAAAAvh9PhBAdQjyKXp/+BiOh/AAA=';

const _animatedWebp =
    'UklGRoQAAABXRUJQVlA4WAoAAAACAAAAtwsAtwsAQU5JTQYAAAAAAAAAAABBTk1GJgAAAAAAAAAAALcLALcLAGQAAAJWUDhMDgAAAC+3y+0CBxAR/Q9ERP8DQU5NRioAAAAAAAAAAAC3CwC3CwBkAAAAVlA4TBEAAAAvt8vtAgfQ//73v/+BiOh/AAA=';

Uint8List _withColorProfile(List<int> simpleWebp) {
  final side = [4999 & 0xff, 4999 >> 8, 0];
  final chunks = [
    ...[...ascii.encode('VP8X'), 10, 0, 0, 0, 0x20, 0, 0, 0, ...side, ...side],
    ...[...ascii.encode('ICCP'), 3, 0, 0, 0, 1, 2, 3, 0],
    ...simpleWebp.skip(12),
  ];
  final size = _uint32(chunks.length + 4).reversed;
  return Uint8List.fromList([...ascii.encode('RIFF'), ...size, ...ascii.encode('WEBP'), ...chunks]);
}

List<int> _uint32(int value) => [value >> 24 & 0xff, value >> 16 & 0xff, value >> 8 & 0xff, value & 0xff];

Uint8List _pngHeader(int side) {
  List<int> chunk(String type, List<int> data) {
    final content = [...ascii.encode(type), ...data];
    return [..._uint32(data.length), ...content, ..._uint32(_crc32(content))];
  }

  return Uint8List.fromList([
    ...[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
    ...chunk('IHDR', [..._uint32(side), ..._uint32(side), 8, 2, 0, 0, 0]),
    ...chunk('IDAT', zlib.encode([0])),
  ]);
}

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = crc.isOdd ? crc >> 1 ^ 0xedb88320 : crc >> 1;
    }
  }
  return crc ^ 0xffffffff;
}

Uint8List _jpeg(int side, {int frame = 0xc0, int colors = 1, bool filler = false}) {
  List<int> segment(int marker, List<int> data) => [
    0xff,
    marker,
    data.length + 2 >> 8,
    data.length + 2 & 0xff,
    ...data,
  ];
  List<int> onlyZeros(int table) => [table, 1, ...List.filled(15, 0), 0];
  final size = [side >> 8, side & 0xff];
  final blocks = (side / 8).ceil();
  return Uint8List.fromList([
    ...[0xff, 0xd8, if (filler) 0xff],
    ...segment(0xdb, [0, ...List.filled(64, 1)]),
    ...segment(frame, [
      ...[8, ...size, ...size, colors],
      for (var color = 1; color <= colors; color++) ...[color, 0x11, 0],
    ]),
    ...segment(0xc4, [...onlyZeros(0x00), ...onlyZeros(0x10)]),
    ...segment(0xda, [1, 1, 0, 0, 63, 0]),
    ...Uint8List(blocks * blocks ~/ 4 + 1),
    ...[0xff, 0xd9],
  ]);
}
