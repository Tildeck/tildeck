import 'dart:ffi';

import 'package:ffi/ffi.dart';

const _currentUser = -0x7fffffff;
const _read = 0x20019;
const _onlyText = 0x2;

List<String> wslDistributions({String key = r'Software\Microsoft\Windows\CurrentVersion\Lxss'}) => using((arena) {
  final registry = DynamicLibrary.open('advapi32.dll');
  final open = registry
      .lookupFunction<
        Int32 Function(IntPtr, Pointer<Utf16>, Uint32, Uint32, Pointer<IntPtr>),
        int Function(int, Pointer<Utf16>, int, int, Pointer<IntPtr>)
      >('RegOpenKeyExW');
  final close = registry.lookupFunction<Int32 Function(IntPtr), int Function(int)>('RegCloseKey');
  final nameAt = registry
      .lookupFunction<
        Int32 Function(IntPtr, Uint32, Pointer<Utf16>, Uint32),
        int Function(int, int, Pointer<Utf16>, int)
      >('RegEnumKeyW');
  final read = registry
      .lookupFunction<
        Int32 Function(IntPtr, Pointer<Utf16>, Pointer<Utf16>, Uint32, Pointer<Void>, Pointer<Utf16>, Pointer<Uint32>),
        int Function(int, Pointer<Utf16>, Pointer<Utf16>, int, Pointer<Void>, Pointer<Utf16>, Pointer<Uint32>)
      >('RegGetValueW');

  final handle = arena<IntPtr>();
  if (open(_currentUser, key.toNativeUtf16(allocator: arena), 0, _read, handle) != 0) return const [];
  final root = handle.value;
  const longest = 512;
  final text = arena<Uint16>(longest).cast<Utf16>();
  final size = arena<Uint32>();
  String? value(String? subkey, String name) {
    size.value = longest * 2;
    final under = subkey == null ? nullptr : subkey.toNativeUtf16(allocator: arena);
    final failed = read(root, under, name.toNativeUtf16(allocator: arena), _onlyText, nullptr, text, size) != 0;
    return failed ? null : text.toDartString();
  }

  try {
    final ids = [for (var i = 0; nameAt(root, i, text, longest) == 0; i++) text.toDartString()];
    final first = value(null, 'DefaultDistribution');
    return [
      for (final id in [
        if (ids.contains(first)) first!,
        for (final id in ids)
          if (id != first) id,
      ])
        ?value(id, 'DistributionName'),
    ];
  } finally {
    close(root);
  }
});
