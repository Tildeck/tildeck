import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/database/database_connection.dart';

import 'databases_support.dart';
import 'fake_database.dart';
import 'golden_test.dart' show loadFonts;

const _phone = Size(400, 860);
const _looks = [
  (
    locale: 'en',
    brightness: Brightness.light,
    size: Size(1100, 700),
    platform: TargetPlatform.windows,
    name: 'desktop_en_light',
  ),
  (
    locale: 'he',
    brightness: Brightness.dark,
    size: Size(1100, 700),
    platform: TargetPlatform.windows,
    name: 'desktop_he_dark',
  ),
  (locale: 'he', brightness: Brightness.light, size: _phone, platform: TargetPlatform.android, name: 'phone_he_light'),
  (locale: 'en', brightness: Brightness.dark, size: _phone, platform: TargetPlatform.android, name: 'phone_en_dark'),
];

const _query = '''-- the best customers of December
SELECT c.name, sum(o.total) AS total
FROM orders o JOIN customers c ON c.id = o.customer_id
WHERE o.created_at >= '2026-12-01'
GROUP BY c.name ORDER BY total DESC;''';

void main() {
  setUpAll(loadFonts);

  for (final look in _looks) {
    testWidgets('databases ${look.name}', (tester) async {
      Future<void> looksLike(String part) =>
          expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/databases_${part}_${look.name}.png'));

      final shown = ShownDatabases(tester);
      await shown.show(size: look.size, locale: look.locale, brightness: look.brightness);
      await looksLike('choice');

      await shown.tap('container-shop-db-1');
      await looksLike('form');
      shown.server.onOpen = (database) => database.answer = (output) {
        output
          ..startTable([(name: 'name', isNumber: false), (name: 'total', isNumber: true)])
          ..finish('SELECT 0');
        final rows = FakeDatabase.sampleRows(0, 5);
        output.tables.single.rows.addAll([
          for (final row in rows.rows.reversed) [row[1], row[3]],
        ]);
        output.tables.single.total = 5;
        output.message(const DatabaseMessage('table "old_orders" does not exist, skipping', isError: false));
      };
      await shown.tap('connectDatabase');
      if (look.size == _phone) await looksLike('tables');
      await shown.tap('relation-public.customers');
      await shown.tap('column-3');
      await looksLike('rows');

      if (look.size == _phone) await shown.page.currentState!.stepBack();
      await tester.pumpAndSettle();
      await shown.type(_query);
      await shown.tap('runQuery');
      shown.databases.open!.editor.took = const Duration(milliseconds: 38);
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
      }
      shown.databases.show(shown.databases.open!.view);
      await tester.pumpAndSettle();
      await looksLike('query');
    }, variant: TargetPlatformVariant.only(look.platform));
  }
}
