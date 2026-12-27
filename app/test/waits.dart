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

  Future<void> untilSaved(PersonalVault vault) => untilDone(() async {
    for (final one in vault.allVaults.where((one) => one.takesChanges)) {
      await one.putAll(const []);
    }
  }, 'the vaults to be saved');

  Future<T> resultOf<T>(Future<T> Function() work) async {
    late T result;
    await untilDone(() async => result = await work(), 'the result');
    return result;
  }

  Future<void> untilDone(Future<void> Function() work, String what) async {
    var done = false;
    await runAsync(() async => work().whenComplete(() => done = true).ignore());
    await until(() => done, what);
  }
}
