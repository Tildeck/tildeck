import 'dart:io';

class VaultLockFile {
  RandomAccessFile? _held;

  static const _heldElsewhereCodes = {11, 13, 33, 35};

  Future<bool> take(File vaultFile) async {
    if (_held != null) return true;
    final RandomAccessFile file;
    try {
      await vaultFile.parent.create(recursive: true);
      file = await File('${vaultFile.path}.lock').open(mode: FileMode.append);
    } on FileSystemException {
      return true;
    }
    try {
      await file.lock(FileLock.exclusive);
      _held = file;
      return true;
    } on FileSystemException catch (e) {
      await file.close();
      return !_heldElsewhereCodes.contains(e.osError?.errorCode);
    }
  }

  void release() {
    _held?.close().ignore();
    _held = null;
  }
}
