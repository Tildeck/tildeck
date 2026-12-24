import 'dart:ffi';

import 'package:ffi/ffi.dart';

typedef _ShellExecuteNative =
    IntPtr Function(IntPtr, Pointer<Utf16>, Pointer<Utf16>, Pointer<Utf16>, Pointer<Utf16>, Int32);
typedef _ShellExecute = int Function(int, Pointer<Utf16>, Pointer<Utf16>, Pointer<Utf16>, Pointer<Utf16>, int);

const _showNormal = 1;
const _greatestError = 32;

bool openInWindows(String path) => using((memory) {
  final shellExecute = DynamicLibrary.open(
    'shell32.dll',
  ).lookupFunction<_ShellExecuteNative, _ShellExecute>('ShellExecuteW');
  final opened = shellExecute(
    0,
    'open'.toNativeUtf16(allocator: memory),
    path.toNativeUtf16(allocator: memory),
    nullptr,
    nullptr,
    _showNormal,
  );
  return opened > _greatestError;
});
