import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;

import 'team_crypto.dart';

class BrokenTeamList implements Exception {
  const BrokenTeamList(this.rule);

  final String rule;

  @override
  String toString() => 'BrokenTeamList($rule)';
}

class TeamNeedsNewerApp implements Exception {
  const TeamNeedsNewerApp();
}

enum TeamRole { reader, editor, manager }

bool takesAccessAway(TeamRole? now, TeamRole? next) =>
    now != null && (next == null || (next == TeamRole.reader && now != TeamRole.reader));

class SignedTeamEvent {
  const SignedTeamEvent(this.bytes, this.signature);

  final Uint8List bytes;
  final Uint8List signature;

  bool sameAs(SignedTeamEvent other) => listEquals(bytes, other.bytes) && listEquals(signature, other.signature);
}

sealed class TeamChange {
  const TeamChange();

  Map<String, Object> toJson();

  static TeamChange _fromJson(Object? json) => switch (json) {
    {'type': 'create_team', 'name': final String name} => CreateTeam(_name(name), _keys(json)),
    {'type': 'rename_team', 'name': final String name} => RenameTeam(_name(name)),
    {'type': 'delete_team'} => const DeleteTeam(),
    {'type': 'add_member', 'account': final String account} => AddMember(_id(account), _keys(json)),
    {'type': 'remove_member', 'account': final String account} => RemoveMember(_id(account)),
    {'type': 'add_owner', 'account': final String account} => AddOwner(_id(account)),
    {'type': 'remove_owner', 'account': final String account} => RemoveOwner(_id(account)),
    {'type': 'create_vault', 'vault': final String vault} => CreateVault(_id(vault), SharedVaultState._fromJson(json)),
    {'type': 'set_vault', 'vault': final String vault} => SetVault(_id(vault), SharedVaultState._fromJson(json)),
    {'type': 'delete_vault', 'vault': final String vault} => DeleteVault(_id(vault)),
    {'type': final String type} when !_types.contains(type) => throw const TeamNeedsNewerApp(),
    _ => throw _notAnEvent,
  };

  static const _types = {
    'create_team',
    'rename_team',
    'delete_team',
    'add_member',
    'remove_member',
    'add_owner',
    'remove_owner',
    'create_vault',
    'set_vault',
    'delete_vault',
  };
}

class CreateTeam extends TeamChange {
  const CreateTeam(this.name, this.keys);

  final String name;
  final PublicMemberKeys keys;

  @override
  Map<String, Object> toJson() => {'type': 'create_team', 'name': name, ..._keysJson(keys)};
}

class RenameTeam extends TeamChange {
  const RenameTeam(this.name);

  final String name;

  @override
  Map<String, Object> toJson() => {'type': 'rename_team', 'name': name};
}

class DeleteTeam extends TeamChange {
  const DeleteTeam();

  @override
  Map<String, Object> toJson() => {'type': 'delete_team'};
}

class AddMember extends TeamChange {
  const AddMember(this.account, this.keys);

  final String account;
  final PublicMemberKeys keys;

  @override
  Map<String, Object> toJson() => {'type': 'add_member', 'account': account, ..._keysJson(keys)};
}

class RemoveMember extends TeamChange {
  const RemoveMember(this.account);

  final String account;

  @override
  Map<String, Object> toJson() => {'type': 'remove_member', 'account': account};
}

class AddOwner extends TeamChange {
  const AddOwner(this.account);

  final String account;

  @override
  Map<String, Object> toJson() => {'type': 'add_owner', 'account': account};
}

class RemoveOwner extends TeamChange {
  const RemoveOwner(this.account);

  final String account;

  @override
  Map<String, Object> toJson() => {'type': 'remove_owner', 'account': account};
}

class SharedVaultState {
  const SharedVaultState({required this.generation, required this.check, required this.access});

  final int generation;
  final String check;
  final Map<String, TeamRole> access;

  bool isManager(String account) => access[account] == TeamRole.manager;

  Map<String, Object> _toJson() => {
    'generation': generation,
    'check': check,
    'access': {for (final MapEntry(:key, :value) in access.entries) key: value.name},
  };

  static SharedVaultState _fromJson(Object? json) => switch (json) {
    {'generation': final int generation, 'check': final String check, 'access': final Map<String, Object?> access} =>
      SharedVaultState(
        generation: _count(generation),
        check: _hash(check),
        access: Map.unmodifiable({
          for (final MapEntry(:key, :value) in access.entries)
            _id(key): TeamRole.values.asNameMap()[value] ?? (throw _notAnEvent),
        }),
      ),
    _ => throw _notAnEvent,
  };
}

class CreateVault extends TeamChange {
  const CreateVault(this.vault, this.state);

  final String vault;
  final SharedVaultState state;

  @override
  Map<String, Object> toJson() => {'type': 'create_vault', 'vault': vault, ...state._toJson()};
}

class SetVault extends TeamChange {
  const SetVault(this.vault, this.state);

  final String vault;
  final SharedVaultState state;

  @override
  Map<String, Object> toJson() => {'type': 'set_vault', 'vault': vault, ...state._toJson()};
}

class DeleteVault extends TeamChange {
  const DeleteVault(this.vault);

  final String vault;

  @override
  Map<String, Object> toJson() => {'type': 'delete_vault', 'vault': vault};
}

sealed class TeamEvent {
  const TeamEvent({required this.account});

  static const _format = 1;

  final String account;

  int get number;
  TeamChange get change;

  Map<String, Object> _links();

  Uint8List encode() =>
      _canonical({'format': _format, 'number': number, 'account': account, 'change': change.toJson(), ..._links()});

  static TeamEvent decode(Uint8List bytes) {
    final TeamEvent event;
    try {
      event = _fromJson(jsonDecode(utf8.decode(bytes)));
    } on FormatException {
      throw _notAnEvent;
    }
    if (!listEquals(event.encode(), bytes)) throw const BrokenTeamList('not in the one allowed form');
    return event;
  }

  static TeamEvent _fromJson(Object? json) {
    if (json case {'format': final int format} when format > _format) throw const TeamNeedsNewerApp();
    return switch (json) {
      {
        'format': _format,
        'number': final int number,
        'account': final String account,
        'change': final Object? change,
      } =>
        switch ((number, TeamChange._fromJson(change), json)) {
          (1, final CreateTeam create, {'random': final String random}) => FirstTeamEvent(
            random: _hash(random),
            account: _id(account),
            change: create,
          ),
          (_, final later, {'team': final String team, 'previous': final String previous}) when later is! CreateTeam =>
            LaterTeamEvent(
              number: _count(number),
              team: _hash(team),
              previous: _hash(previous),
              account: _id(account),
              change: later,
            ),
          _ => throw _notAnEvent,
        },
      _ => throw _notAnEvent,
    };
  }
}

class FirstTeamEvent extends TeamEvent {
  const FirstTeamEvent({required this.random, required super.account, required this.change});

  final String random;

  @override
  final CreateTeam change;

  @override
  int get number => 1;

  @override
  Map<String, Object> _links() => {'random': random};
}

class LaterTeamEvent extends TeamEvent {
  const LaterTeamEvent({
    required this.number,
    required this.team,
    required this.previous,
    required super.account,
    required this.change,
  });

  final String team;
  final String previous;

  @override
  final int number;

  @override
  final TeamChange change;

  @override
  Map<String, Object> _links() => {'team': team, 'previous': previous};
}

const _notAnEvent = BrokenTeamList('not an event');
const _longestNameInBytes = 200;
final _halfOfASurrogatePair = RegExp(r'[\ud800-\udfff]', unicode: true);
const _largestNumber = 9007199254740991;
final _uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');

Map<String, Object> _keysJson(PublicMemberKeys keys) => {'signing_key': keys.signing, 'receiving_key': keys.receiving};

PublicMemberKeys _keys(Object? json) => switch (json) {
  {'signing_key': final String signing, 'receiving_key': final String receiving} => (
    signing: _hash(signing),
    receiving: _hash(receiving),
  ),
  _ => throw _notAnEvent,
};

String _id(String id) => _uuid.hasMatch(id) ? id : throw _notAnEvent;

int _count(int number) => number >= 1 && number <= _largestNumber ? number : throw _notAnEvent;

String _hash(String text) {
  final bytes = base64.decode(text);
  return bytes.length == 32 && base64.encode(bytes) == text ? text : throw _notAnEvent;
}

String _name(String name) =>
    !_halfOfASurrogatePair.hasMatch(name) && utf8.encode(name).length <= _longestNameInBytes ? name : throw _notAnEvent;

Uint8List _canonical(Map<String, Object> json) => Uint8List.fromList(utf8.encode(jsonEncode(_sorted(json))));

Object _sorted(Object value) =>
    value is Map<String, Object> ? {for (final key in value.keys.toList()..sort()) key: _sorted(value[key]!)} : value;
