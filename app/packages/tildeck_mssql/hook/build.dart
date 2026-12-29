import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

void main(List<String> arguments) => build(arguments, (input, output) async {
  if (!input.config.buildCodeAssets) return;
  final code = input.config.code;
  final source = input.packageRoot.resolve('go/');
  final library = input.outputDirectory.resolve(code.targetOS.dylibFileName('tildeck_mssql'));
  final cache = input.outputDirectoryShared;
  final go = await Process.run(
    'go',
    ['build', '-trimpath', '-buildvcs=false', '-buildmode=c-shared', '-ldflags=-s -w', '-o', library.toFilePath(), '.'],
    workingDirectory: source.toFilePath(),
    environment: {
      'CGO_ENABLED': '1',
      'GOOS': _systems[code.targetOS]!,
      'GOARCH': _architectures[code.targetArchitecture]!,
      'GOARM': '7',
      'GOTOOLCHAIN': 'local',
      'GOFLAGS': '-mod=readonly -modcacherw',
      'GOPATH': cache.resolve('go/').toFilePath(),
      'GOCACHE': cache.resolve('go-build/').toFilePath(),
      if (code.targetOS == OS.android) 'CC': _androidCompiler(code),
    },
  );
  if (go.exitCode != 0) throw ProcessException('go', const ['build'], '${go.stdout}${go.stderr}', go.exitCode);
  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: '${input.packageName}.dart',
      linkMode: DynamicLoadingBundled(),
      file: library,
    ),
  );
  output.dependencies.addAll([
    for (final file in Directory.fromUri(source).listSync())
      if (file is File) file.uri,
  ]);
});

const _systems = {OS.android: 'android', OS.linux: 'linux', OS.windows: 'windows'};

const _architectures = {
  Architecture.arm: 'arm',
  Architecture.arm64: 'arm64',
  Architecture.ia32: '386',
  Architecture.x64: 'amd64',
};

const _androidTargets = {
  Architecture.arm: 'armv7a-linux-androideabi',
  Architecture.arm64: 'aarch64-linux-android',
  Architecture.ia32: 'i686-linux-android',
  Architecture.x64: 'x86_64-linux-android',
};

String _androidCompiler(CodeConfig code) {
  final clang = code.cCompiler!.compiler.toFilePath();
  return '"$clang" --target=${_androidTargets[code.targetArchitecture]}${code.android.targetNdkApi}';
}
