import 'dart:ffi';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/platform/security_keys.dart';
import 'package:tildeck/platform/security_keys_windows.dart';

void main() {
  test('the structures are as large as webauthn.h makes them on a 64-bit system', () {
    expect(
      [
        sizeOf<Guid>(),
        sizeOf<RpEntity>(),
        sizeOf<UserEntity>(),
        sizeOf<ClientData>(),
        sizeOf<CoseParameter>(),
        sizeOf<CoseParameters>(),
        sizeOf<Credential>(),
        sizeOf<Credentials>(),
        sizeOf<CredProtect>(),
        sizeOf<Extension>(),
        sizeOf<Extensions>(),
        sizeOf<MakeCredentialOptions>(),
        sizeOf<GetAssertionOptions>(),
        sizeOf<CredentialAttestation>(),
        sizeOf<Assertion>(),
      ],
      [16, 32, 40, 24, 24, 16, 24, 16, 8, 24, 16, 72, 80, 32, 32],
    );
  });

  test('what Windows answers becomes a problem the person can act on', () {
    SecurityKeyFailure failure(int code) => windowsSecurityKeyProblem(code.toSigned(32)).failure;
    for (final cancelled in [0x80090036, 0x800704c7, 0x800705b4]) {
      expect(failure(cancelled), SecurityKeyFailure.cancelled);
    }
    expect(failure(0x80090011), SecurityKeyFailure.otherKey);
    expect(failure(0x80090029), SecurityKeyFailure.algorithm);
    final unknown = windowsSecurityKeyProblem(0x80004005.toSigned(32));
    expect((unknown.failure, unknown.detail), (SecurityKeyFailure.failed, '0x80004005'));
  });
}
