import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:tildeck/termius/indexed_db.dart';
import 'package:tildeck/termius/windows_credential.dart';

import '../test/termius_database_test.dart' show databasesOf;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Windows opens the databases of a browser with its own SQLite', (tester) async {
    final folder = (await tester.runAsync(() => databasesOf('sqlite')))!;
    final rows = readIndexedDb(folder, mustHave: 'hosts', stores: {'hosts', 'snippets'});
    expect(rows['hosts'], hasLength(3));
    expect('${rows['snippets']!.single.fields!['script']}'.split('\n'), hasLength(120));
  }, skip: !Platform.isWindows);

  testWidgets('a generic credential of Windows is read as it was written', (tester) async {
    final target = 'tildeck-test-$pid', random = Random.secure();
    final secret = Uint8List.fromList(List.generate(44, (_) => random.nextInt(256)));
    expect(readWindowsCredential(target), isNull);
    _write(target, secret);
    addTearDown(() => _delete(target));
    final read = readWindowsCredential(target)!;
    expect(read.length == secret.length && Iterable<int>.generate(44).every((i) => read[i] == secret[i]), isTrue);
  }, skip: !Platform.isWindows);
}

final _windows = DynamicLibrary.open('advapi32.dll');

void _write(String target, Uint8List secret) => using((arena) {
  final write = _windows
      .lookupFunction<Int32 Function(Pointer<WindowsCredential>, Uint32), int Function(Pointer<WindowsCredential>, int)>(
        'CredWriteW',
      );
  final bytes = arena<Uint8>(secret.length)..asTypedList(secret.length).setAll(0, secret);
  final credential = arena<WindowsCredential>();
  credential.cast<Uint8>().asTypedList(sizeOf<WindowsCredential>()).fillRange(0, sizeOf<WindowsCredential>(), 0);
  credential.ref
    ..type = genericCredential
    ..target = target.toNativeUtf16(allocator: arena)
    ..secret = bytes
    ..secretLength = secret.length
    ..persistence = 1;
  expect(write(credential, 0), isNot(0));
});

void _delete(String target) => using((arena) {
  final delete = _windows
      .lookupFunction<Int32 Function(Pointer<Utf16>, Uint32, Uint32), int Function(Pointer<Utf16>, int, int)>(
        'CredDeleteW',
      );
  expect(delete(target.toNativeUtf16(allocator: arena), genericCredential, 0), isNot(0));
});
