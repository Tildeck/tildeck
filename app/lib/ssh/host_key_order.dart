import 'package:dartssh2/dartssh2.dart';

import 'known_hosts.dart';

List<SSHHostkeyType> hostKeysPreferring(KnownHost? known, List<SSHHostkeyType> usual) {
  bool sameKeyKind(SSHHostkeyType type) => known != null && _keyKind(type.name) == _keyKind(known.type);
  return [...usual.where(sameKeyKind), ...usual.where((type) => !sameKeyKind(type))];
}

String _keyKind(String algorithm) => algorithm.startsWith('rsa-sha2-') ? 'ssh-rsa' : algorithm;
