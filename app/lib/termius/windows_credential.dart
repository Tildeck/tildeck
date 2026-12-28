import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

const genericCredential = 1;

final class WindowsCredential extends Struct {
  @Uint32()
  external int flags;
  @Uint32()
  external int type;
  external Pointer<Utf16> target;
  external Pointer<Utf16> comment;
  @Uint32()
  external int writtenLow;
  @Uint32()
  external int writtenHigh;
  @Uint32()
  external int secretLength;
  external Pointer<Uint8> secret;
  @Uint32()
  external int persistence;
  @Uint32()
  external int attributeCount;
  external Pointer<Void> attributes;
  external Pointer<Utf16> alias;
  external Pointer<Utf16> user;
}

Uint8List? readWindowsCredential(String target) => using((arena) {
  final windows = DynamicLibrary.open('advapi32.dll');
  final read = windows
      .lookupFunction<
        Int32 Function(Pointer<Utf16>, Uint32, Uint32, Pointer<Pointer<WindowsCredential>>),
        int Function(Pointer<Utf16>, int, int, Pointer<Pointer<WindowsCredential>>)
      >('CredReadW');
  final free = windows
      .lookupFunction<Void Function(Pointer<WindowsCredential>), void Function(Pointer<WindowsCredential>)>('CredFree');
  final found = arena<Pointer<WindowsCredential>>();
  if (read(target.toNativeUtf16(allocator: arena), genericCredential, 0, found) == 0) return null;
  try {
    final secret = found.value.ref.secret.asTypedList(found.value.ref.secretLength);
    final copy = Uint8List.fromList(secret);
    secret.fillRange(0, secret.length, 0);
    return copy;
  } finally {
    free(found.value);
  }
});
