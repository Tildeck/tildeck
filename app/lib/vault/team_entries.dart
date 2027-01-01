part of 'models.dart';

class SharedVaultNameEntry extends VaultEntry {
  const SharedVaultNameEntry(this.name) : super(id: fixedId);

  static const recordType = 'shared_vault_name';
  static const fixedId = '00000000-0000-4000-8000-000000000003';

  final String name;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {'name': name};

  static SharedVaultNameEntry fromJson(String id, Map<String, dynamic> d) => SharedVaultNameEntry(d['name'] as String);
}

sealed class EntryOfOneAccount extends VaultEntry {
  const EntryOfOneAccount({required super.id, required this.ownAccount});

  final String ownAccount;
}

class JoinedTeamEntry extends EntryOfOneAccount {
  const JoinedTeamEntry({
    required super.id,
    required super.ownAccount,
    required this.team,
    required this.addedBy,
    required this.addedByKeys,
  });

  static const recordType = 'joined_team';

  final String team;
  final String addedBy;
  final PublicMemberKeys addedByKeys;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'own_account': ownAccount,
    'team': team,
    'added_by': addedBy,
    ..._keysJson(addedByKeys),
  };

  static JoinedTeamEntry fromJson(String id, Map<String, dynamic> d) => JoinedTeamEntry(
    id: id,
    ownAccount: d['own_account'] as String,
    team: d['team'] as String,
    addedBy: d['added_by'] as String,
    addedByKeys: _keysIn(d),
  );
}

class TeamContactEntry extends EntryOfOneAccount {
  const TeamContactEntry({
    required super.id,
    required super.ownAccount,
    required this.account,
    required this.address,
    required this.keys,
    required this.compared,
  });

  static const recordType = 'team_contact';

  final String account;
  final String address;
  final PublicMemberKeys keys;
  final bool compared;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'own_account': ownAccount,
    'account': account,
    'address': address,
    ..._keysJson(keys),
    'compared': compared,
  };

  static TeamContactEntry fromJson(String id, Map<String, dynamic> d) => TeamContactEntry(
    id: id,
    ownAccount: d['own_account'] as String,
    account: d['account'] as String,
    address: d['address'] as String,
    keys: _keysIn(d),
    compared: d['compared'] as bool,
  );
}

class ReaderKnownHostEntry extends EntryOfOneAccount {
  const ReaderKnownHostEntry({
    required super.id,
    required super.ownAccount,
    required this.vault,
    required this.host,
    required this.port,
    required this.keyType,
    required this.fingerprint,
  });

  static const recordType = 'reader_known_host';

  final String vault;
  final String host;
  final int port;
  final String keyType;
  final String fingerprint;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'own_account': ownAccount,
    'vault': vault,
    'host': host,
    'port': port,
    'key_type': keyType,
    'fingerprint': fingerprint,
  };

  static ReaderKnownHostEntry fromJson(String id, Map<String, dynamic> d) => ReaderKnownHostEntry(
    id: id,
    ownAccount: d['own_account'] as String,
    vault: d['vault'] as String,
    host: d['host'] as String,
    port: d['port'] as int,
    keyType: d['key_type'] as String,
    fingerprint: d['fingerprint'] as String,
  );
}

class OwnKeyForSharedHostEntry extends EntryOfOneAccount {
  const OwnKeyForSharedHostEntry({
    required super.id,
    required super.ownAccount,
    required this.vault,
    required this.hostId,
    required this.keyId,
  });

  static const recordType = 'own_key_for_shared_host';

  final String vault;
  final String hostId;
  final String keyId;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'own_account': ownAccount,
    'vault': vault,
    'shared_host_id': hostId,
    'key_id': keyId,
  };

  static OwnKeyForSharedHostEntry fromJson(String id, Map<String, dynamic> d) => OwnKeyForSharedHostEntry(
    id: id,
    ownAccount: d['own_account'] as String,
    vault: d['vault'] as String,
    hostId: d['shared_host_id'] as String,
    keyId: d['key_id'] as String,
  );
}

class OwnSignInForSharedHostEntry extends EntryOfOneAccount {
  const OwnSignInForSharedHostEntry({
    required super.id,
    required super.ownAccount,
    required this.vault,
    required this.hostId,
    required this.username,
    this.identityId,
    this.keyId,
    this.password,
    this.serverKey,
  });

  static const recordType = 'own_sign_in_for_shared_host';

  final String vault;
  final String hostId;
  final String username;
  final String? identityId;
  final String? keyId;
  final String? password;
  final KnownHost? serverKey;

  OwnSignInForSharedHostEntry keptAs(String id, {required KnownHost? serverKey}) => OwnSignInForSharedHostEntry(
    id: id,
    ownAccount: ownAccount,
    vault: vault,
    hostId: hostId,
    username: username,
    identityId: identityId,
    keyId: keyId,
    password: password,
    serverKey: serverKey,
  );

  bool choosesLike(OwnSignInForSharedHostEntry other) =>
      username == other.username &&
      identityId == other.identityId &&
      keyId == other.keyId &&
      password == other.password;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'own_account': ownAccount,
    'vault': vault,
    'shared_host_id': hostId,
    'username': username,
    'identity_id': identityId,
    'key_id': keyId,
    'password': password,
    'server_key_type': serverKey?.type,
    'server_fingerprint': serverKey?.fingerprint,
  };

  static OwnSignInForSharedHostEntry fromJson(String id, Map<String, dynamic> d) => OwnSignInForSharedHostEntry(
    id: id,
    ownAccount: d['own_account'] as String,
    vault: d['vault'] as String,
    hostId: d['shared_host_id'] as String,
    username: d['username'] as String,
    identityId: d['identity_id'] as String?,
    keyId: d['key_id'] as String?,
    password: d['password'] as String?,
    serverKey: switch ((d['server_key_type'], d['server_fingerprint'])) {
      (final String type, final String fingerprint) => KnownHost(type: type, fingerprint: fingerprint),
      _ => null,
    },
  );
}

Map<String, Object> _keysJson(PublicMemberKeys keys) => {'signing_key': keys.signing, 'receiving_key': keys.receiving};

PublicMemberKeys _keysIn(Map<String, dynamic> d) =>
    (signing: d['signing_key'] as String, receiving: d['receiving_key'] as String);
