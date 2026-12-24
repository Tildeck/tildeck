import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show setEquals;

import 'document_store.dart';
import 'entry.dart';
import 'file_store.dart';
import 'transfers.dart';

class UnfinishedDownloads {
  UnfinishedDownloads(this._center, {required this.resolveFile});

  final TransferCenter _center;
  final Future<File> Function() resolveFile;

  var _kept = <String>{};
  Set<String>? _written = {};
  var _saving = Future<void>.value();
  Timer? _timer;

  static const _writeAfter = Duration(seconds: 1);

  Future<void> start() async {
    final file = await resolveFile();
    try {
      if (jsonDecode(await file.readAsString()) case final List<dynamic> addresses) {
        _written = addresses.whereType<String>().toSet();
      }
    } on FormatException {
      _written = {};
    } on FileSystemException {
      _written = {};
    }
    for (final address in {...?_written}) {
      if (!await _remove(address)) _kept = {..._kept, address};
    }
    await _save();
    _center.addListener(_later);
  }

  static Future<bool> _remove(String address) async {
    try {
      if (address.startsWith('content:')) {
        if (isDraft(await DocumentStore.nameOf(address) ?? '')) await DocumentStore.delete(address);
      } else if (isDraft(address)) {
        await File(address).delete();
      }
      return true;
    } catch (e) {
      return problemOf(e) == FileProblem.notFound;
    }
  }

  void _later() => _timer ??= Timer(_writeAfter, () {
    _timer = null;
    _save();
  });

  Future<void> _save() => _saving = _saving.then((_) => _write()).onError((_, _) {});

  Future<void> _write() async {
    final now = {..._kept, ..._center.unfinishedHere};
    if (setEquals(now, _written)) return;
    _written = null;
    final file = await resolveFile();
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(now.toList()));
    _written = now;
  }

  void dispose() {
    _timer?.cancel();
    _center.removeListener(_later);
  }
}
