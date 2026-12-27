import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/transfers.dart';
import 'package:tildeck/local/local_shell.dart';
import 'package:tildeck/platform/clipboard_files.dart';
import 'package:tildeck/ssh/file_browser.dart' show parentOf;
import 'package:tildeck/ssh/ssh_connector.dart' show ConnectProblem, ConnectionTarget;
import 'package:tildeck/ui/attach_files.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_files.dart';
import 'fake_shell.dart' show FakeClipboard, FakeShell, SshLikeSession;
import 'test_secrets.dart';

class _Page extends StatefulWidget {
  const _Page(this.server, this.platform);

  final FakeServer server;
  final FakeFilesPlatform platform;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  late final attachments = Attachments(
    this,
    filesOf: (_) => FakeServerBrowser(widget.server),
    platform: widget.platform,
  );

  @override
  Widget build(BuildContext context) => const Scaffold();
}

const _clipboard = MethodChannel('tildeck/clipboard');

void _copied(WidgetTester tester, Map<String, Object?>? copied) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_clipboard, (_) async => copied);
  addTearDown(() => messenger.setMockMethodCallHandler(_clipboard, null));
}

Uint8List _bitmap({required int alpha}) {
  final header = ByteData(40)
    ..setUint32(0, 40, Endian.little)
    ..setInt32(4, 2, Endian.little)
    ..setInt32(8, 1, Endian.little)
    ..setUint16(12, 1, Endian.little)
    ..setUint16(14, 32, Endian.little);
  return Uint8List.fromList([
    ...header.buffer.asUint8List(),
    ...[0, 0, 255, alpha],
    ...[255, 0, 0, alpha],
  ]);
}

void main() {
  late FakeServer server;
  late FakeLocalStore here;
  late FakeFilesPlatform platform;
  late FakeShell shell;
  late Attachments attachments;

  Future<void> start(WidgetTester tester, {bool ssh = true, Map<String, String> remote = const {}}) async {
    server = FakeServer(remote, ['/tmp']);
    here = FakeLocalStore({'/me/a.txt': 'a', '/me/it is.txt': 'b'});
    platform = FakeFilesPlatform();
    shell = FakeShell(ssh: ssh);
    await tester.pumpWidget(fakeApp(_Page(server, platform)));
    await shell.open(tester);
    attachments = tester.state<_PageState>(find.byType(_Page)).attachments;
    addTearDown(TransferCenter.instance.clearEnded);
  }

  Future<void> choose(WidgetTester tester, List<String> paths) async {
    platform.chosenFiles = (store: here, entries: [for (final path in paths) here.entries[path]!]);
    await attachments.choose(shell.session);
    await tester.pump();
  }

  testWidgets('chosen files go to the home folder, and their quoted paths wait at the prompt', (tester) async {
    await start(tester);
    await choose(tester, ['/me/a.txt', '/me/it is.txt']);
    expect(server.textOf('/home/deploy/a.txt'), 'a');
    expect(server.textOf('/home/deploy/it is.txt'), 'b');
    expect(shell.line, "/home/deploy/a.txt '/home/deploy/it is.txt' ");
    expect(shell.commands, isEmpty);
  });

  testWidgets('files go to the folder the shell reports while it is there', (tester) async {
    await start(tester, remote: {'/srv/www/index.html': ''});
    final session = shell.session as SshLikeSession..folder = '/srv/www';
    await choose(tester, ['/me/a.txt']);
    expect(shell.line, '/srv/www/a.txt ');
    session.folder = '/srv/gone';
    await choose(tester, ['/me/a.txt']);
    expect(shell.line, '/srv/www/a.txt /home/deploy/a.txt ');
  });

  testWidgets('a taken name asks, and the name the file got is typed', (tester) async {
    await start(tester, remote: {'/home/deploy/a.txt': 'theirs'});
    for (final (answer, typed) in [(ConflictAnswer.skip, ''), (ConflictAnswer.keepBoth, "'/home/deploy/a (2).txt' ")]) {
      platform.chosenFiles = (store: here, entries: [here.entries['/me/a.txt']!]);
      final done = attachments.choose(shell.session);
      await tester.pump();
      final transfer = TransferCenter.instance.transfers.firstWhere((transfer) => transfer.question != null);
      expect(attachments.belongsTo(shell.session, transfer), isTrue);
      transfer.question!.answer(answer);
      await done;
      await tester.pump();
      expect(server.textOf('/home/deploy/a.txt'), 'theirs');
      expect(shell.line, typed);
    }
  });

  testWidgets('a copied picture goes to a new folder only its owner can open', (tester) async {
    await start(tester);
    _copied(tester, {'png': Uint8List.fromList('picture'.codeUnits)});
    expect(await attachments.paste(shell.session), isTrue);
    await waitFor(tester, () => shell.line.isNotEmpty);
    final path = shell.line.trim();
    expect(path, matches(RegExp(r'^/tmp/tildeck-[0-9a-f]{12,}/picture-\d{8}-\d{6}\.png$')));
    expect(server.textOf(path), 'picture');
    expect(server.madeWith[parentOf(path)], 0x1c0);
  });

  testWidgets('a copied picture goes to the home folder of a server without /tmp', (tester) async {
    await start(tester);
    _copied(tester, {'png': Uint8List.fromList('picture'.codeUnits)});
    server.allRefusedUnder = '/tmp';
    await attachments.paste(shell.session);
    await waitFor(tester, () => shell.line.isNotEmpty);
    expect(shell.line, startsWith('/home/deploy/picture-'));
  });

  testWidgets('copied files are uploaded, and copied text is left to the terminal', (tester) async {
    await start(tester);
    _copied(tester, null);
    expect(await attachments.paste(shell.session), isFalse);
    final file = (await tester.runAsync(() async {
      final folder = await Directory.systemTemp.createTemp('tildeck-attach');
      addTearDown(() => folder.delete(recursive: true));
      return File('${folder.path}/b c.txt')..writeAsStringSync('copied');
    }))!;
    _copied(tester, {
      'paths': [file.path],
    });
    unawaited(attachments.paste(shell.session));
    await waitFor(tester, () => shell.line.isNotEmpty);
    expect(shell.line, "'/home/deploy/b c.txt' ");
    expect(server.textOf('/home/deploy/b c.txt'), 'copied');
  });

  testWidgets('a session that cannot take the path now says where the file is', (tester) async {
    await start(tester);
    final clipboard = FakeClipboard(tester);
    server.writesWaitFor = Completer();
    platform.chosenFiles = (store: here, entries: [here.entries['/me/it is.txt']!]);
    final done = attachments.choose(shell.session);
    await tester.pump();
    shell.session.disconnect();
    server.writesWaitFor!.complete();
    await done;
    await tester.pumpAndSettle();
    expect(shell.line, isEmpty);
    expect(find.text('Uploaded to /home/deploy/it is.txt'), findsOneWidget);
    await tester.tap(find.text('Copy the path'));
    expect(clipboard.copied, ["'/home/deploy/it is.txt'"]);
  });

  testWidgets('a session that went to another server meanwhile does not get the path', (tester) async {
    await start(tester);
    server.writesWaitFor = Completer();
    platform.chosenFiles = (store: here, entries: [here.entries['/me/a.txt']!]);
    final done = attachments.choose(shell.session);
    await tester.pump();
    shell.session.target = const ConnectionTarget(host: 'elsewhere', username: 'ops');
    server.writesWaitFor!.complete();
    await done;
    await tester.pumpAndSettle();
    expect(shell.line, isEmpty);
    expect(find.text('Uploaded to /home/deploy/a.txt'), findsOneWidget);
  });

  testWidgets('where a file is shows after the unlock, not over the lock', (tester) async {
    await start(tester);
    final secret = testSecret();
    final vault = (await tester.runAsync(() async {
      final folder = await Directory.systemTemp.createTemp('tildeck-attach');
      addTearDown(() => folder.delete(recursive: true));
      final vault = PersonalVault(
        crypto: VaultCrypto.load(),
        resolveFile: () async => File('${folder.path}/vault.json'),
      );
      await vault.load();
      await vault.create(secret);
      return vault..lock();
    }))!;
    shell.session.vault = vault;
    server.writesWaitFor = Completer();
    platform.chosenFiles = (store: here, entries: [here.entries['/me/a.txt']!]);
    final done = attachments.choose(shell.session);
    await tester.pump();
    shell.session.disconnect();
    server.writesWaitFor!.complete();
    await tester.pump();
    await tester.pump();
    expect(find.byType(SnackBar), findsNothing);
    await tester.runAsync(() => vault.unlock(secret));
    await done;
    await tester.pumpAndSettle();
    expect(find.text('Uploaded to /home/deploy/a.txt'), findsOneWidget);
  });

  testWidgets('paths dropped on a local terminal stay in it while typing goes to all', (tester) async {
    await start(tester);
    final server = FakeShell();
    await server.open(tester);
    final local = shell.session
      ..target = const ConnectionTarget.local(LocalShell(LocalShellKind.cmd, 'cmd.exe'), 'cmd')
      ..alsoTypedIn = [server.session];
    await attachments.drop(local, [r'C:\$(reboot) a.txt']);
    await tester.pump();
    expect(shell.line, r'"C:\$(reboot) a.txt" ');
    expect(server.sent, isEmpty);
  });

  testWidgets('a Windows server gets its own kind of path', (tester) async {
    await start(tester);
    server
      ..homeFolder = '/C:/Users/me'
      ..addFolder('/C:/Users/me');
    await choose(tester, ['/me/it is.txt']);
    expect(shell.line, r'"C:\Users\me\it is.txt" ');
  });

  testWidgets('a terminal without files says so, and nothing is sent', (tester) async {
    await start(tester, ssh: false);
    await attachments.drop(shell.session, ['/me/a.txt']);
    await tester.pump();
    expect(find.text('This terminal cannot take files. SSH and local terminals can.'), findsOneWidget);
    expect(shell.sent, isEmpty);
    expect(TransferCenter.instance.transfers, isEmpty);
  });

  testWidgets('a server that refuses the files says why', (tester) async {
    await start(tester);
    server.refusal = ConnectProblem.unreachable;
    server.drop();
    await choose(tester, ['/me/a.txt']);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(shell.line, isEmpty);
  });

  test('a copied bitmap without alpha is a picture one can see', () async {
    final png = await pngOfBitmap(_bitmap(alpha: 0));
    final image = (await (await ui.instantiateImageCodec(png)).getNextFrame()).image;
    final pixels = (await image.toByteData())!;
    expect((image.width, image.height), (2, 1));
    expect(pixels.buffer.asUint8List(), [255, 0, 0, 255, 0, 0, 255, 255]);
  });
}
