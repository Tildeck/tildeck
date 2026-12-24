import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/cloud/aws_signature.dart';

const _publishedExampleKeyId = 'AKIDEXAMPLE';
const _publishedExampleSecret = 'wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY';
const _publishedExampleSessionToken = '6e86291e8372ff2a2260956d9b8aae1d763fbf315fa00fa31553b73ebf194267';

void main() {
  group("AWS's published signing test suite (awslabs/aws-c-auth, aws-signing-test-suite/v4)", () {
    for (final (name, method, url, headers, body, token, signature) in [
      (
        'get-vanilla',
        'GET',
        'https://example.amazonaws.com/',
        const <String, String>{},
        '',
        '',
        '5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31',
      ),
      (
        'get-vanilla-query-order-key-case',
        'GET',
        'https://example.amazonaws.com/?Param2=value2&Param1=value1',
        const <String, String>{},
        '',
        '',
        'b97d918cfa904a5beff61c982a1b6f458b799221646efd99d3219ec94cdf2500',
      ),
      (
        'get-header-value-trim',
        'GET',
        'https://example.amazonaws.com/',
        const {'My-Header1': ' value1', 'My-Header2': ' "a   b   c"'},
        '',
        '',
        'acc3ed3afb60bb290fc8d2dd0098b9911fcaa05412b367055dee359757a9c736',
      ),
      (
        'get-vanilla-with-session-token',
        'GET',
        'https://example.amazonaws.com/',
        const <String, String>{},
        '',
        _publishedExampleSessionToken,
        '07ec1639c89043aa0e3e2de82b96708f198cceab042d4a97044c66dd9f74e7f8',
      ),
      (
        'post-vanilla',
        'POST',
        'https://example.amazonaws.com/',
        const <String, String>{},
        '',
        '',
        '5da7c1a2acd57cee7505fc6676e4e544621c30862966e37dddb68e92efbe5d6b',
      ),
      (
        'post-x-www-form-urlencoded',
        'POST',
        'https://example.amazonaws.com/',
        const {
          'Content-Type': 'application/x-www-form-urlencoded',
          'Content-Length': '13',
          'X-Amz-Content-Sha256': '9095672bbd1f56dfc5b65f3e153adc8731a4a654192329106275f4c7b24d0b6e',
        },
        'Param1=value1',
        '',
        'd3875051da38690788ef43de4db0d8f280229d82040bfac253562e56c3f20e0b',
      ),
    ]) {
      test(name, () {
        final signed = signAws(
          key: AwsKey(id: _publishedExampleKeyId, secret: _publishedExampleSecret, sessionToken: token),
          region: 'us-east-1',
          service: 'service',
          at: DateTime.utc(2015, 8, 30, 12, 36),
          method: method,
          url: Uri.parse(url),
          headers: headers,
          body: body,
        );
        expect(signed['authorization'], endsWith('Signature=$signature'));
        expect(signed['authorization'], contains('$_publishedExampleKeyId/20150830/us-east-1/service/aws4_request'));
      });
    }
  });
}
