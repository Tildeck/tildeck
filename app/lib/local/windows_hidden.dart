import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

const _attributeHidden = 0x2;
const _nameOffset = 44;
const _findDataSize = 592;
const _invalidHandle = -1;

Future<Set<String>> hiddenNamesIn(String folder) => Isolate.run(() => _hiddenNames(folder));

Set<String> _hiddenNames(String folder) => using((memory) {
  final kernel = DynamicLibrary.open('kernel32.dll');
  final findFirst = kernel
      .lookupFunction<IntPtr Function(Pointer<Utf16>, Pointer<Uint8>), int Function(Pointer<Utf16>, Pointer<Uint8>)>(
        'FindFirstFileW',
      );
  final findNext = kernel.lookupFunction<Int32 Function(IntPtr, Pointer<Uint8>), int Function(int, Pointer<Uint8>)>(
    'FindNextFileW',
  );
  final findClose = kernel.lookupFunction<Int32 Function(IntPtr), int Function(int)>('FindClose');

  final found = memory<Uint8>(_findDataSize);
  final everything = folder.endsWith(r'\') ? '$folder*' : '$folder\\*';
  final search = findFirst(everything.toNativeUtf16(allocator: memory), found);
  if (search == _invalidHandle) return const {};
  final hidden = <String>{};
  try {
    do {
      if (found.cast<Uint32>().value & _attributeHidden != 0) {
        hidden.add((found + _nameOffset).cast<Utf16>().toDartString());
      }
    } while (findNext(search, found) != 0);
  } finally {
    findClose(search);
  }
  return hidden;
});
