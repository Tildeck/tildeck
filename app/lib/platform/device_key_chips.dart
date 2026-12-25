import 'dart:io';
import 'dart:typed_data';

import 'biometric.dart';

enum ChipKeyState { here, missing, invalidated, unavailable }

abstract interface class DeviceKeyChips {
  Future<bool> supported();
  Future<Uint8List> create(String id);
  Future<ChipKeyState> stateOf(String id);
  Future<Uint8List> sign(String id, Uint8List data, BiometricPromptText text);
  Future<void> cancelPrompt();
  Future<void> remove(String id);

  static DeviceKeyChips? get device => Platform.isAndroid || Platform.isWindows ? const ChannelDeviceKeyChips() : null;
}

class ChannelDeviceKeyChips implements DeviceKeyChips {
  const ChannelDeviceKeyChips();

  @override
  Future<bool> supported() async {
    try {
      return await callBiometrics<String>('keySupport') == 'available';
    } on BiometricException {
      return false;
    }
  }

  @override
  Future<Uint8List> create(String id) => callBiometrics<Uint8List>('createKey', {'id': id});

  @override
  Future<ChipKeyState> stateOf(String id) async {
    try {
      return ChipKeyState.values.asNameMap()[await callBiometrics<String>('keyState', {'id': id})] ??
          ChipKeyState.unavailable;
    } on BiometricException {
      return ChipKeyState.unavailable;
    }
  }

  @override
  Future<Uint8List> sign(String id, Uint8List data, BiometricPromptText text) =>
      callBiometrics<Uint8List>('signWithKey', {'id': id, 'data': data, ...text.toMap()});

  @override
  Future<void> cancelPrompt() => callBiometrics<void>('cancelPrompt');

  @override
  Future<void> remove(String id) => callBiometrics<void>('removeKey', {'id': id});
}
