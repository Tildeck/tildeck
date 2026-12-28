import 'dart:io';

import 'window_security.dart';

const longestDeviceName = 100;

Future<String> deviceName() async => Platform.isAndroid
    ? readableDeviceName(await WindowSecurity.channel.invokeMethod<String>('deviceName'), otherwise: 'Android')
    : readableDeviceName(Platform.localHostname, otherwise: Platform.operatingSystem);

String readableDeviceName(String? given, {required String otherwise}) {
  final name = String.fromCharCodes((given ?? '').trim().runes.take(longestDeviceName)).trim();
  return name.isEmpty || name == 'localhost' ? otherwise : name;
}
