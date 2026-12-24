import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/vault/vault.dart';

extension Waits on WidgetTester {
  Future<void> until(bool Function() done, String what) async {
    for (var i = 0; i < 1500; i++) {
      if (done()) return;
      await runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await pump(const Duration(milliseconds: 20));
    }
    fail('timed out waiting for $what');
  }

  Future<void> untilSaved(Vault vault) async {
    var written = false;
    await runAsync(() async => vault.putAll(const []).whenComplete(() => written = true).ignore());
    await until(() => written, 'the vault to be saved');
  }
}
