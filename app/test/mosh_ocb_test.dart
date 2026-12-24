import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/mosh/ocb.dart';

const _vectors = [
  (nonce: 'BBAA99887766554433221100', data: '', plain: '', sealed: '785407BFFFC8AD9EDCC5520AC9111EE6'),
  (
    nonce: 'BBAA99887766554433221101',
    data: '0001020304050607',
    plain: '0001020304050607',
    sealed: '6820B3657B6F615A5725BDA0D3B4EB3A257C9AF1F8F03009',
  ),
  (nonce: 'BBAA99887766554433221102', data: '0001020304050607', plain: '', sealed: '81017F8203F081277152FADE694A0A00'),
  (
    nonce: 'BBAA99887766554433221103',
    data: '',
    plain: '0001020304050607',
    sealed: '45DD69F8F5AAE72414054CD1F35D82760B2CD00D2F99BFA9',
  ),
  (
    nonce: 'BBAA99887766554433221104',
    data: '000102030405060708090A0B0C0D0E0F',
    plain: '000102030405060708090A0B0C0D0E0F',
    sealed: '571D535B60B277188BE5147170A9A22C3AD7A4FF3835B8C5701C1CCEC8FC3358',
  ),
  (
    nonce: 'BBAA99887766554433221105',
    data: '000102030405060708090A0B0C0D0E0F',
    plain: '',
    sealed: '8CF761B6902EF764462AD86498CA6B97',
  ),
  (
    nonce: 'BBAA99887766554433221106',
    data: '',
    plain: '000102030405060708090A0B0C0D0E0F',
    sealed: '5CE88EC2E0692706A915C00AEB8B2396F40E1C743F52436BDF06D8FA1ECA343D',
  ),
  (
    nonce: 'BBAA99887766554433221107',
    data: '000102030405060708090A0B0C0D0E0F1011121314151617',
    plain: '000102030405060708090A0B0C0D0E0F1011121314151617',
    sealed: '1CA2207308C87C010756104D8840CE1952F09673A448A122C92C62241051F57356D7F3C90BB0E07F',
  ),
  (
    nonce: 'BBAA99887766554433221108',
    data: '000102030405060708090A0B0C0D0E0F1011121314151617',
    plain: '',
    sealed: '6DC225A071FC1B9F7C69F93B0F1E10DE',
  ),
  (
    nonce: 'BBAA99887766554433221109',
    data: '',
    plain: '000102030405060708090A0B0C0D0E0F1011121314151617',
    sealed: '221BD0DE7FA6FE993ECCD769460A0AF2D6CDED0C395B1C3CE725F32494B9F914D85C0B1EB38357FF',
  ),
  (
    nonce: 'BBAA9988776655443322110A',
    data: '000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F',
    plain: '000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F',
    sealed: 'BD6F6C496201C69296C11EFD138A467ABD3C707924B964DEAFFC40319AF5A48540FBBA186C5553C68AD9F592A79A4240',
  ),
  (
    nonce: 'BBAA9988776655443322110B',
    data: '000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F',
    plain: '',
    sealed: 'FE80690BEE8A485D11F32965BC9D2A32',
  ),
  (
    nonce: 'BBAA9988776655443322110C',
    data: '',
    plain: '000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F',
    sealed: '2942BFC773BDA23CABC6ACFD9BFD5835BD300F0973792EF46040C53F1432BCDFB5E1DDE3BC18A5F840B52E653444D5DF',
  ),
  (
    nonce: 'BBAA9988776655443322110D',
    data: '000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F2021222324252627',
    plain: '000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F2021222324252627',
    sealed:
        'D5CA91748410C1751FF8A2F618255B68A0A12E093FF454606E59F9C1D0DDC54B65E8628E568BAD7AED07BA06A4A69483A7035490C5769E60',
  ),
  (
    nonce: 'BBAA9988776655443322110E',
    data: '000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F2021222324252627',
    plain: '',
    sealed: 'C5CD9D1850C141E358649994EE701B68',
  ),
  (
    nonce: 'BBAA9988776655443322110F',
    data: '',
    plain: '000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F2021222324252627',
    sealed:
        '4412923493C57D5DE0D700F753CCE0D1D2D95060122E9F15A5DDBFC5787E50B5CC55EE507BCB084E479AD363AC366B95A98CA5F3000B1479',
  ),
];

Uint8List _hex(String text) =>
    Uint8List.fromList([for (var i = 0; i < text.length; i += 2) int.parse(text.substring(i, i + 2), radix: 16)]);

String _text(Uint8List bytes) => [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join().toUpperCase();

void main() {
  test('the sample results of RFC 7253 for a 128 bit key and tag', () {
    final ocb = AesOcb(_hex('000102030405060708090A0B0C0D0E0F'));
    expect(_vectors, hasLength(16));
    for (final v in _vectors) {
      expect(_text(ocb.seal(_hex(v.nonce), _hex(v.plain), associatedData: _hex(v.data))), v.sealed, reason: v.nonce);
      expect(_text(ocb.open(_hex(v.nonce), _hex(v.sealed), associatedData: _hex(v.data))!), v.plain, reason: v.nonce);
    }
  });

  test('the iterated result of RFC 7253 over every length up to 127 bytes', () {
    final ocb = AesOcb(Uint8List(16)..[15] = 128);
    final all = BytesBuilder();
    Uint8List nonce(int n) => Uint8List(12)..buffer.asByteData().setUint32(8, n);
    for (var i = 0; i < 128; i++) {
      final s = Uint8List(i);
      all
        ..add(ocb.seal(nonce(3 * i + 1), s, associatedData: s))
        ..add(ocb.seal(nonce(3 * i + 2), s))
        ..add(ocb.seal(nonce(3 * i + 3), Uint8List(0), associatedData: s));
    }
    final result = ocb.seal(nonce(385), Uint8List(0), associatedData: all.takeBytes());
    expect(_text(result), '67E944D23256C5E0B6C61FA22FDF1EA2');
  });

  test('a changed byte, another nonce, or a cut message does not open', () {
    final ocb = AesOcb(_hex('000102030405060708090A0B0C0D0E0F'));
    final nonce = _hex('BBAA99887766554433221100');
    final sealed = ocb.seal(nonce, _hex('00112233445566778899AABBCCDDEEFF0011'));
    for (var i = 0; i < sealed.length; i++) {
      expect(ocb.open(nonce, Uint8List.fromList(sealed)..[i] ^= 1), isNull, reason: 'byte $i');
    }
    expect(ocb.open(_hex('BBAA99887766554433221101'), sealed), isNull);
    expect(ocb.open(nonce, Uint8List.sublistView(sealed, 0, sealed.length - 1)), isNull);
    expect(ocb.open(nonce, Uint8List(15)), isNull);
  });
}
