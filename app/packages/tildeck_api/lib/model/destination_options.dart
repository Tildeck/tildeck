//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class DestinationOptions {
  /// Returns a new [DestinationOptions] instance.
  DestinationOptions({
    this.accessKeyId,
    this.bucket,
    this.encryption,
    this.endpoint,
    this.folder = '',
    this.host,
    this.hostKey,
    required this.kind,
    this.passphrase,
    this.password,
    this.port,
    this.privateKey,
    this.region,
    this.secretAccessKey,
    this.url,
    this.username,
  });

  /// S3
  String? accessKeyId;

  /// S3
  String? bucket;

  /// FTP
  DestinationOptionsEncryptionEnum? encryption;

  /// S3; absent for Amazon
  String? endpoint;

  /// With S3, the folder inside the bucket
  String folder;

  /// SFTP and FTP
  String? host;

  /// SFTP: the key that the user accepted, as type and base64
  String? hostKey;

  DestinationOptionsKindEnum kind;

  /// Opens the private key
  String? passphrase;

  /// SFTP, FTP, and WebDAV
  String? password;

  /// SFTP and FTP
  ///
  /// Minimum value: 1
  /// Maximum value: 65535
  int? port;

  /// SFTP, in place of a password
  String? privateKey;

  /// S3
  String? region;

  /// S3
  String? secretAccessKey;

  /// WebDAV
  String? url;

  /// SFTP, FTP, and WebDAV
  String? username;

  @override
  bool operator ==(Object other) => identical(this, other) || other is DestinationOptions &&
    other.accessKeyId == accessKeyId &&
    other.bucket == bucket &&
    other.encryption == encryption &&
    other.endpoint == endpoint &&
    other.folder == folder &&
    other.host == host &&
    other.hostKey == hostKey &&
    other.kind == kind &&
    other.passphrase == passphrase &&
    other.password == password &&
    other.port == port &&
    other.privateKey == privateKey &&
    other.region == region &&
    other.secretAccessKey == secretAccessKey &&
    other.url == url &&
    other.username == username;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (accessKeyId == null ? 0 : accessKeyId!.hashCode) +
    (bucket == null ? 0 : bucket!.hashCode) +
    (encryption == null ? 0 : encryption!.hashCode) +
    (endpoint == null ? 0 : endpoint!.hashCode) +
    (folder.hashCode) +
    (host == null ? 0 : host!.hashCode) +
    (hostKey == null ? 0 : hostKey!.hashCode) +
    (kind.hashCode) +
    (passphrase == null ? 0 : passphrase!.hashCode) +
    (password == null ? 0 : password!.hashCode) +
    (port == null ? 0 : port!.hashCode) +
    (privateKey == null ? 0 : privateKey!.hashCode) +
    (region == null ? 0 : region!.hashCode) +
    (secretAccessKey == null ? 0 : secretAccessKey!.hashCode) +
    (url == null ? 0 : url!.hashCode) +
    (username == null ? 0 : username!.hashCode);

  @override
  String toString() => 'DestinationOptions[accessKeyId=$accessKeyId, bucket=$bucket, encryption=$encryption, endpoint=$endpoint, folder=$folder, host=$host, hostKey=$hostKey, kind=$kind, passphrase=$passphrase, password=$password, port=$port, privateKey=$privateKey, region=$region, secretAccessKey=$secretAccessKey, url=$url, username=$username]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
    if (this.accessKeyId != null) {
      json[r'access_key_id'] = this.accessKeyId;
    } else {
      json[r'access_key_id'] = null;
    }
    if (this.bucket != null) {
      json[r'bucket'] = this.bucket;
    } else {
      json[r'bucket'] = null;
    }
    if (this.encryption != null) {
      json[r'encryption'] = this.encryption;
    } else {
      json[r'encryption'] = null;
    }
    if (this.endpoint != null) {
      json[r'endpoint'] = this.endpoint;
    } else {
      json[r'endpoint'] = null;
    }
      json[r'folder'] = this.folder;
    if (this.host != null) {
      json[r'host'] = this.host;
    } else {
      json[r'host'] = null;
    }
    if (this.hostKey != null) {
      json[r'host_key'] = this.hostKey;
    } else {
      json[r'host_key'] = null;
    }
      json[r'kind'] = this.kind;
    if (this.passphrase != null) {
      json[r'passphrase'] = this.passphrase;
    } else {
      json[r'passphrase'] = null;
    }
    if (this.password != null) {
      json[r'password'] = this.password;
    } else {
      json[r'password'] = null;
    }
    if (this.port != null) {
      json[r'port'] = this.port;
    } else {
      json[r'port'] = null;
    }
    if (this.privateKey != null) {
      json[r'private_key'] = this.privateKey;
    } else {
      json[r'private_key'] = null;
    }
    if (this.region != null) {
      json[r'region'] = this.region;
    } else {
      json[r'region'] = null;
    }
    if (this.secretAccessKey != null) {
      json[r'secret_access_key'] = this.secretAccessKey;
    } else {
      json[r'secret_access_key'] = null;
    }
    if (this.url != null) {
      json[r'url'] = this.url;
    } else {
      json[r'url'] = null;
    }
    if (this.username != null) {
      json[r'username'] = this.username;
    } else {
      json[r'username'] = null;
    }
    return json;
  }

  /// Returns a new [DestinationOptions] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static DestinationOptions? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'kind'), 'Required key "DestinationOptions[kind]" is missing from JSON.');
        assert(json[r'kind'] != null, 'Required key "DestinationOptions[kind]" has a null value in JSON.');
        return true;
      }());

      return DestinationOptions(
        accessKeyId: mapValueOfType<String>(json, r'access_key_id'),
        bucket: mapValueOfType<String>(json, r'bucket'),
        encryption: DestinationOptionsEncryptionEnum.fromJson(json[r'encryption']),
        endpoint: mapValueOfType<String>(json, r'endpoint'),
        folder: mapValueOfType<String>(json, r'folder') ?? '',
        host: mapValueOfType<String>(json, r'host'),
        hostKey: mapValueOfType<String>(json, r'host_key'),
        kind: DestinationOptionsKindEnum.fromJson(json[r'kind'])!,
        passphrase: mapValueOfType<String>(json, r'passphrase'),
        password: mapValueOfType<String>(json, r'password'),
        port: mapValueOfType<int>(json, r'port'),
        privateKey: mapValueOfType<String>(json, r'private_key'),
        region: mapValueOfType<String>(json, r'region'),
        secretAccessKey: mapValueOfType<String>(json, r'secret_access_key'),
        url: mapValueOfType<String>(json, r'url'),
        username: mapValueOfType<String>(json, r'username'),
      );
    }
    return null;
  }

  static List<DestinationOptions> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <DestinationOptions>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = DestinationOptions.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, DestinationOptions> mapFromJson(dynamic json) {
    final map = <String, DestinationOptions>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = DestinationOptions.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of DestinationOptions-objects as value to a dart map
  static Map<String, List<DestinationOptions>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<DestinationOptions>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = DestinationOptions.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'kind',
  };
}

/// FTP
enum DestinationOptionsEncryptionEnum {
  explicit._(r'explicit'),
  implicit._(r'implicit'),
  none._(r'none'),
  ;

  /// Instantiate a new enum with the provided value.
  const DestinationOptionsEncryptionEnum._(this._value);

  /// The underlying value of this enum member.
  final String _value;

  @override
  String toString() => _value;

  /// Encodes this enum as a value suitable for JSON.
  String toJson() => _value;

  /// Returns the instance of [DestinationOptionsEncryptionEnum] that was successfully decoded
  /// from the passed [value] on success, null otherwise.
  static DestinationOptionsEncryptionEnum? fromJson(dynamic value) => DestinationOptionsEncryptionEnumTypeTransformer().decode(value);

  /// Returns a [List] containing instances of [DestinationOptionsEncryptionEnum]
  /// that were successfully decoded from the passed [JSON][json].
  static List<DestinationOptionsEncryptionEnum> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <DestinationOptionsEncryptionEnum>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = DestinationOptionsEncryptionEnum.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }
}

/// Transformation class that can [encode] an instance of [DestinationOptionsEncryptionEnum] to String,
/// and [decode] dynamic data back to [DestinationOptionsEncryptionEnum].
class DestinationOptionsEncryptionEnumTypeTransformer {
  factory DestinationOptionsEncryptionEnumTypeTransformer() => _instance ??= const DestinationOptionsEncryptionEnumTypeTransformer._();

  const DestinationOptionsEncryptionEnumTypeTransformer._();

  String encode(DestinationOptionsEncryptionEnum data) => data._value;

  /// Returns the instance of [DestinationOptionsEncryptionEnum] that was successfully decoded
  /// from the passed [data] value on success, null otherwise.
  ///
  /// If [allowNull] is true and the [dynamic value][data] cannot be decoded successfully,
  /// then null is returned. However, if [allowNull] is false and the [dynamic value][data]
  /// cannot be decoded successfully, then an [UnimplementedError] is thrown.
  ///
  /// The [allowNull] is very handy when an API changes and a new enum value is added or removed,
  /// and users are still using an old app with the old code.
  DestinationOptionsEncryptionEnum? decode(dynamic data, {bool allowNull = true}) {
    if (data is DestinationOptionsEncryptionEnum) {
      return data;
    }
    if (data != null) {
      switch (data) {
        case r'explicit': return DestinationOptionsEncryptionEnum.explicit;
        case r'implicit': return DestinationOptionsEncryptionEnum.implicit;
        case r'none': return DestinationOptionsEncryptionEnum.none;
        default:
          if (!allowNull) {
            throw ArgumentError('Unknown enum value to decode: $data');
          }
      }
    }
    return null;
  }

  /// The singleton instance of this transformer.
  static DestinationOptionsEncryptionEnumTypeTransformer? _instance;
}



enum DestinationOptionsKindEnum {
  s3._(r's3'),
  sftp._(r'sftp'),
  ftp._(r'ftp'),
  webdav._(r'webdav'),
  ;

  /// Instantiate a new enum with the provided value.
  const DestinationOptionsKindEnum._(this._value);

  /// The underlying value of this enum member.
  final String _value;

  @override
  String toString() => _value;

  /// Encodes this enum as a value suitable for JSON.
  String toJson() => _value;

  /// Returns the instance of [DestinationOptionsKindEnum] that was successfully decoded
  /// from the passed [value] on success, null otherwise.
  static DestinationOptionsKindEnum? fromJson(dynamic value) => DestinationOptionsKindEnumTypeTransformer().decode(value);

  /// Returns a [List] containing instances of [DestinationOptionsKindEnum]
  /// that were successfully decoded from the passed [JSON][json].
  static List<DestinationOptionsKindEnum> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <DestinationOptionsKindEnum>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = DestinationOptionsKindEnum.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }
}

/// Transformation class that can [encode] an instance of [DestinationOptionsKindEnum] to String,
/// and [decode] dynamic data back to [DestinationOptionsKindEnum].
class DestinationOptionsKindEnumTypeTransformer {
  factory DestinationOptionsKindEnumTypeTransformer() => _instance ??= const DestinationOptionsKindEnumTypeTransformer._();

  const DestinationOptionsKindEnumTypeTransformer._();

  String encode(DestinationOptionsKindEnum data) => data._value;

  /// Returns the instance of [DestinationOptionsKindEnum] that was successfully decoded
  /// from the passed [data] value on success, null otherwise.
  ///
  /// If [allowNull] is true and the [dynamic value][data] cannot be decoded successfully,
  /// then null is returned. However, if [allowNull] is false and the [dynamic value][data]
  /// cannot be decoded successfully, then an [UnimplementedError] is thrown.
  ///
  /// The [allowNull] is very handy when an API changes and a new enum value is added or removed,
  /// and users are still using an old app with the old code.
  DestinationOptionsKindEnum? decode(dynamic data, {bool allowNull = true}) {
    if (data is DestinationOptionsKindEnum) {
      return data;
    }
    if (data != null) {
      switch (data) {
        case r's3': return DestinationOptionsKindEnum.s3;
        case r'sftp': return DestinationOptionsKindEnum.sftp;
        case r'ftp': return DestinationOptionsKindEnum.ftp;
        case r'webdav': return DestinationOptionsKindEnum.webdav;
        default:
          if (!allowNull) {
            throw ArgumentError('Unknown enum value to decode: $data');
          }
      }
    }
    return null;
  }

  /// The singleton instance of this transformer.
  static DestinationOptionsKindEnumTypeTransformer? _instance;
}


