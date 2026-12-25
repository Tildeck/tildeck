import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'window_security.dart';

Future<void> copySecret(String secret) => defaultTargetPlatform == TargetPlatform.android
    ? WindowSecurity.channel.invokeMethod('copySecret', secret)
    : Clipboard.setData(ClipboardData(text: secret));
