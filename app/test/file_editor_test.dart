import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';
import 'package:tildeck/ui/file_editor_page.dart';

import 'fake_files.dart';

const _path = '/etc/app/app.conf';

void main() {
  late FakeServer server;
  late FakeServerBrowser browser;

  setUp(() {
    server = FakeServer({_path: 'port=80\nhost=a\nhost=b\n'});
    browser = FakeServerBrowser(server);
  });

  tearDown(() => browser.dispose());

  FileEditorPageState editor(WidgetTester tester) => tester.state(find.byType(FileEditorPage));

  Future<void> edit(WidgetTester tester, String text) async {
    editor(tester).text.text = text;
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester) async {
    final file = (await browser.openText(server.entries[_path]!))!;
    await tester.pumpWidget(
      fakeApp(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                key: const ValueKey('openEditor'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => FileEditorPage(browser: browser, file: file),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tap(tester, 'openEditor');
  }

  testWidgets('edit and save; a change on the server asks; leaving unsaved asks', (tester) async {
    await open(tester);
    bool canSave() => tester.widget<ButtonStyleButton>(find.byKey(const ValueKey('saveFile'))).enabled;
    expect(canSave(), isFalse, reason: 'nothing to save yet');
    await edit(tester, 'port=8080\n');
    expect(find.text('app.conf *'), findsOneWidget);
    await tap(tester, 'saveFile');
    expect(server.textOf(_path), 'port=8080\n');
    expect(find.text('app.conf'), findsOneWidget, reason: 'saved: no longer marked');

    server.addFile(_path, 'someone else');
    await edit(tester, 'port=8081\n');
    await tap(tester, 'saveFile');
    expect(find.text('Changed on the server'), findsOneWidget);
    expect(server.textOf(_path), 'someone else');
    await tap(tester, 'saveAnyway');
    expect(server.textOf(_path), 'port=8081\n');

    await edit(tester, 'port=9090\n');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Discard your changes?'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('editorText')), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tap(tester, 'discardChanges');
    expect(find.byKey(const ValueKey('openEditor')), findsOneWidget, reason: 'left without saving');
    expect(server.textOf(_path), 'port=8081\n');
  });

  testWidgets('back to the text as it was saved is not a change', (tester) async {
    await open(tester);
    await edit(tester, 'port=8080\n');
    expect(find.text('app.conf *'), findsOneWidget);
    await edit(tester, 'port=80\nhost=a\nhost=b\n');
    expect(find.text('app.conf'), findsOneWidget);
  });

  testWidgets('a connection that dropped keeps the text, and the next save connects again', (tester) async {
    await open(tester);
    await edit(tester, 'port=8080\n');
    server.drop();
    await tap(tester, 'saveFile');
    expect(find.byKey(const ValueKey('editorProblem')), findsOneWidget);
    expect(server.textOf(_path), 'port=80\nhost=a\nhost=b\n', reason: 'what was there is whole');
    server.online = true;
    await tap(tester, 'saveAgain');
    expect(find.byKey(const ValueKey('editorProblem')), findsNothing);
    expect(server.textOf(_path), 'port=8080\n');
  });

  testWidgets('the change that the user agreed to replace is the only one that is replaced', (tester) async {
    await open(tester);
    await edit(tester, 'port=8080\n');
    server.addFile(_path, 'someone else');
    await tap(tester, 'saveFile');
    server.addFile(_path, 'someone else, later');
    await tap(tester, 'saveAnyway');
    expect(server.textOf(_path), 'someone else, later');
    expect(find.text('Changed on the server'), findsOneWidget);
    await tap(tester, 'saveAnyway');
    expect(server.textOf(_path), 'port=8080\n');
  });

  testWidgets('a change that comes while a save runs is asked about once', (tester) async {
    await open(tester);
    await edit(tester, 'port=8080\n');
    final gate = server.writesWaitFor = Completer();
    await tester.tap(find.byKey(const ValueKey('saveFile')));
    await tester.pump();
    server.addFile(_path, 'someone else');
    gate.complete();
    await tester.pumpAndSettle();
    expect(server.textOf(_path), 'someone else');
    expect(find.text('Changed on the server'), findsOneWidget);
    await tap(tester, 'saveAnyway');
    expect(server.textOf(_path), 'port=8080\n');
    expect(find.text('Changed on the server'), findsNothing);
  });

  testWidgets('a save that was cut off half way asks before the next one, which repairs the file', (tester) async {
    server.takesNoNewFiles = true;
    await open(tester);
    await edit(tester, 'port=8080\n');
    final gate = server.writesWaitFor = Completer();
    await tester.tap(find.byKey(const ValueKey('saveFile')));
    await tester.pump();
    server.drop();
    gate.complete();
    await tester.pumpAndSettle();
    expect(server.textOf(_path), isEmpty);
    expect(find.textContaining('only partly written'), findsOneWidget);

    server
      ..online = true
      ..writesWaitFor = null;
    await tap(tester, 'saveAgain');
    expect(find.textContaining('The last save was cut off.'), findsOneWidget);
    server.addFile(_path, 'put right by someone else');
    await tap(tester, 'saveAnyway');
    expect(server.textOf(_path), 'put right by someone else');
    await tap(tester, 'saveAnyway');
    expect(server.textOf(_path), 'port=8080\n');
    expect(find.byKey(const ValueKey('editorProblem')), findsNothing);
  });

  testWidgets('text is found, counted, and stepped through', (tester) async {
    await open(tester);
    await tap(tester, 'editorFind');
    await tester.enterText(find.byKey(const ValueKey('editorFindInput')), 'host');
    await waitFor(tester, () => find.text('1/2').evaluate().isNotEmpty);
    await tap(tester, 'findNext');
    expect(find.text('2/2'), findsOneWidget);
    await tap(tester, 'findClose');
    expect(find.byKey(const ValueKey('editorFindInput')), findsNothing);
  });

  testWidgets('what a phone keyboard types arrives where the cursor is', (tester) async {
    await open(tester);
    await tester.tapAt(tester.getTopLeft(find.byType(CodeEditor)) + const Offset(300, 16));
    await tester.pumpAndSettle();
    final state = tester.testTextInput.editingState!;
    final line = state['text'] as String;
    final at = state['selectionExtent'] as int;
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/textinput',
      const JSONMethodCodec().encodeMethodCall(
        MethodCall('TextInputClient.updateEditingStateWithDeltas', [
          -1,
          {
            'deltas': [
              {
                'oldText': line,
                'deltaText': '80',
                'deltaStart': at,
                'deltaEnd': at,
                'selectionBase': at + 2,
                'selectionExtent': at + 2,
                'selectionAffinity': 'TextAffinity.downstream',
                'selectionIsDirectional': false,
                'composingBase': -1,
                'composingExtent': -1,
              },
            ],
          },
        ]),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(editor(tester).text.text, 'port=8080\nhost=a\nhost=b\n');
  });
}
