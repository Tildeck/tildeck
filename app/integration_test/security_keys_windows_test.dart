import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:tildeck/platform/security_keys_windows.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test('Windows has every function that security keys need', () {
    final api = WebAuthn()..lookUpEverything();
    final id = api.newCancellationId();
    expect(id, hasLength(16));
    expect(id.toSet(), hasLength(greaterThan(1)));
  });
}
