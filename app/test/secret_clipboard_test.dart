import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/platform/secret_clipboard.dart';
import 'package:tildeck/platform/window_security.dart';

import 'test_secrets.dart';

void main() {
  testWidgets(
    'Android is told that a copied secret is one; elsewhere it is copied as text',
    variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.windows}),
    (tester) async {
      final secret = testSecret();
      final calls = <(String, Object?)>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      for (final channel in [WindowSecurity.channel, SystemChannels.platform]) {
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add((call.method, call.arguments is Map ? (call.arguments as Map)['text'] : call.arguments));
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }
      await copySecret(secret);
      expect(calls, [(defaultTargetPlatform == TargetPlatform.android ? 'copySecret' : 'Clipboard.setData', secret)]);
    },
  );
}
