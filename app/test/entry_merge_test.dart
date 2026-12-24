import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/vault/entry_merge.dart';
import 'package:tildeck/vault/models.dart';

void main() {
  test('a snippet that both vaults hold is not doubled when it last ran on other hosts', () {
    const mine = SnippetEntry(id: 'a', name: 'Uptime', command: 'uptime', targets: ['web']);
    const theirs = SnippetEntry(id: 'b', name: 'Uptime', command: 'uptime', targets: ['db']);
    const other = SnippetEntry(id: 'c', name: 'Uptime', command: 'uptime -p');
    final merge = mergeEntries(mine: [mine, other], theirs: [theirs], taken: {'b'}, newId: () => 'new');
    expect(merge.already, 1);
    expect([for (final entry in merge.add) entry.id], ['c']);
  });
}
