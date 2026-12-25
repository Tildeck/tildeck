import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/ssh/snippet_variables.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/snippets_page.dart';
import 'package:tildeck/vault/models.dart';

void main() {
  test('variables are found once each, in order, and filled in', () {
    const command = 'sudo systemctl restart {{service}} && journalctl -u {{ service }} -n {{lines}} # {{not a var}}';
    expect(variablesIn(command), ['service', 'lines']);
    expect(
      fillVariables(command, {'service': 'nginx', 'lines': '50'}),
      'sudo systemctl restart nginx && journalctl -u nginx -n 50 # {{not a var}}',
    );
    expect(fillVariables('echo {{x}}', {}), 'echo {{x}}', reason: 'no value: as written');
    expect(variablesIn('uptime'), isEmpty);
  });

  test('the templates of other programs are sent as they are', () {
    for (final command in [
      "docker ps --format '{{.Names}} {{.Status}}'",
      "docker inspect -f '{{range .Mounts}}{{.Source}} {{else}}none{{end}}' web",
      "docker inspect -f '{{ if .State.Running }}{{ .Name }}{{ end }}' web",
    ]) {
      expect(variablesIn(command), isEmpty, reason: command);
      expect(fillVariables(command, const {}), command);
    }
    const mixed = "docker logs {{name}} && docker ps --filter name={{ name }} --format '{{.ID}}'";
    expect(variablesIn(mixed), ['name']);
    expect(fillVariables(mixed, {'name': 'web'}), "docker logs web && docker ps --filter name=web --format '{{.ID}}'");
  });

  test('names that worked before still do', () {
    const command = 'seq {{start}} {{end}} {{2nd}} {{_x}} {{a.b-c}}';
    expect(variablesIn(command), ['start', 'end', '2nd', '_x', 'a.b-c']);
    expect(fillVariables(command, {'start': '1', 'end': '9'}), 'seq 1 9 {{2nd}} {{_x}} {{a.b-c}}');
  });

  test('a name after an exclamation mark is sent in braces, not asked for', () {
    const command = 'ansible {{group}} -m debug -a "msg={{! inventory_hostname }} {{!item}}"';
    expect(variablesIn(command), ['group']);
    expect(
      fillVariables(command, {'group': '{{!web}}'}),
      'ansible {{!web}} -m debug -a "msg={{ inventory_hostname }} {{item}}"',
    );
  });

  testWidgets('running a snippet asks for its variables, and offers the last values', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: Builder(
          builder: (c) {
            context = c;
            return const Scaffold();
          },
        ),
      ),
    );
    const snippet = SnippetEntry(id: 's1', name: 'Restart', command: 'systemctl restart {{service}}');
    var result = snippetCommandToRun(context, snippet);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('variable-service')), 'nginx');
    await tester.tap(find.byKey(const ValueKey('runWithVariables')));
    await tester.pumpAndSettle();
    expect(await result, 'systemctl restart nginx');

    result = snippetCommandToRun(context, snippet);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const ValueKey('variable-service'))).controller!.text, 'nginx');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(await result, isNull, reason: 'cancelled: nothing runs');

    expect(await snippetCommandToRun(context, const SnippetEntry(id: 's2', name: 'Up', command: 'uptime')), 'uptime');
    expect(
      await snippetCommandToRun(context, const SnippetEntry(id: 's3', name: 'Echo', command: 'echo {{!item}}')),
      'echo {{item}}',
    );
  });
}
