import 'dart:math';

import 'package:flutter/services.dart';

/// Why a master password is refused (docs/security-model.md).
enum PasswordProblem { tooShort, common }

const minMasterPasswordLength = 12;

/// The built-in list of common passwords that are long enough to pass the
/// length rule.
class CommonPasswords {
  CommonPasswords(this._passwords);

  final Set<String> _passwords;

  static Future<CommonPasswords> load(AssetBundle bundle) async {
    final text = await bundle.loadString('assets/security/common-passwords.txt');
    return CommonPasswords({
      for (final line in text.split('\n'))
        if (line.isNotEmpty && !line.startsWith('#')) line.trim(),
    });
  }

  bool contains(String password) => _passwords.contains(password.toLowerCase());
}

PasswordProblem? checkMasterPassword(String password, CommonPasswords common) {
  if (password.runes.length < minMasterPasswordLength) return PasswordProblem.tooShort;
  if (common.contains(password)) return PasswordProblem.common;
  return null;
}

enum PasswordStrength { weak, fair, strong }

PasswordStrength passwordStrength(String password) {
  final runes = password.runes.toList();
  var pool = 0;
  if (password.contains(RegExp('[a-z]'))) pool += 26;
  if (password.contains(RegExp('[A-Z]'))) pool += 26;
  if (password.contains(RegExp('[0-9]'))) pool += 10;
  if (password.contains(RegExp('[^a-zA-Z0-9]'))) pool += 33;
  var counted = 0, lastStep = 2;
  for (var i = 0; i < runes.length; i++) {
    final step = i == 0 ? 2 : runes[i] - runes[i - 1];
    final continuesRun = step.abs() <= 1 && step == lastStep;
    if (!continuesRun) counted++;
    lastStep = step;
  }
  counted = min(counted, runes.toSet().length * 2);
  final bits = counted * log(max(pool, 1)) / ln2;
  if (bits < 60) return PasswordStrength.weak;
  return bits < 100 ? PasswordStrength.fair : PasswordStrength.strong;
}
