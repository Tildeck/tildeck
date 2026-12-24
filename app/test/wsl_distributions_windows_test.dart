import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/local/wsl_distributions.dart';

void main() {
  test('the distributions are read from the registry, the default one first', () async {
    const key = r'Software\TildeckTest\Lxss';
    Future<void> reg(List<String> arguments) async {
      final result = await Process.run('reg', arguments);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    }

    addTearDown(() => Process.run('reg', ['delete', r'HKCU\Software\TildeckTest', '/f']));
    expect(wslDistributions(key: key), isEmpty);
    await reg(['add', 'HKCU\\$key', '/v', 'DefaultDistribution', '/d', '{b}', '/f']);
    for (final (id, name) in [('{a}', 'Debian'), ('{b}', 'Ubuntu-26.04')]) {
      await reg(['add', 'HKCU\\$key\\$id', '/v', 'DistributionName', '/d', name, '/f']);
    }
    await reg(['add', 'HKCU\\$key\\{c}', '/f']);
    expect(wslDistributions(key: key), ['Ubuntu-26.04', 'Debian']);
  }, skip: Platform.isWindows ? null : 'Windows only');
}
