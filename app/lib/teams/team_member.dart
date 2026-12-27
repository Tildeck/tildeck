import '../sync/sync_server.dart';
import 'team_crypto.dart';

class OtherMemberKeysOnServer implements Exception {
  const OtherMemberKeysOnServer();
}

class TeamMember {
  const TeamMember._(this.account, this.keys);

  final String account;
  final MemberKeys keys;

  static Future<TeamMember> publish(SyncServer server, String token, MemberKeys keys) async {
    final stored = await server.publishMemberKeys(token, keys.public);
    if ((signing: stored.signingKey, receiving: stored.receivingKey) != keys.public) {
      throw const OtherMemberKeysOnServer();
    }
    return TeamMember._(stored.accountId, keys);
  }
}
