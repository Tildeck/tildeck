import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/ssh_connector.dart';

void main() {
  test('the ciphers offered are those the library trusts by default, no more and no fewer', () {
    expect(modernAlgorithms.cipher.toSet(), const SSHAlgorithms().cipher.toSet());
  });

  test('the key exchanges offered are those the library trusts by default, the post-quantum one first', () {
    expect(modernAlgorithms.kex, const SSHAlgorithms().kex);
    expect(modernAlgorithms.kex.first, SSHKexType.mlkem768x25519);
    expect(withOldAlgorithms.kex.first, SSHKexType.mlkem768x25519);
  });
}
