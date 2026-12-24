import 'dart:typed_data';

import 'entry.dart';
import 'file_store.dart';

class MemoryStore extends LocalStore {
  MemoryStore(String name, this._bytes)
    : entry = RemoteEntry(
        name: name,
        path: name,
        isDirectory: false,
        isLink: false,
        size: _bytes.length,
        modified: DateTime.now(),
      );

  final RemoteEntry entry;
  final Uint8List _bytes;

  @override
  Future<RemoteEntry?> info(String path) async => entry;

  @override
  Stream<Uint8List> read(String path, {int offset = 0}) => Stream.value(Uint8List.sublistView(_bytes, offset));
}
