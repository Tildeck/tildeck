import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:tildeck/local/windows_shell.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Windows says when it could not open a file', (tester) async {
    expect(openInWindows(r'C:\no such folder\nothing, here.txt'), isFalse);
  }, skip: !Platform.isWindows);
}
