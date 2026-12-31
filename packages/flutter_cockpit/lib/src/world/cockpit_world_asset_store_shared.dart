import 'dart:typed_data';

/// Structured failure thrown when storing or resolving a world binary asset.
final class CockpitWorldAssetException implements Exception {
  const CockpitWorldAssetException({required this.code, required this.message});

  final String code;
  final String message;

  @override
  String toString() => 'CockpitWorldAssetException($code): $message';
}

/// Validates that [sha256] is a 64-character lowercase hexadecimal digest.
final RegExp cockpitWorldAssetSha256Pattern = RegExp(r'^[a-f0-9]{64}$');

/// Pure-Dart FIPS 180-4 streaming SHA-256 hasher (zero external dependencies).
final class CockpitWorldSha256Hasher {
  static const int _mask32 = 0xffffffff;
  static const List<int> _k = <int>[
    0x428a2f98,
    0x71374491,
    0xb5c0fbcf,
    0xe9b5dba5,
    0x3956c25b,
    0x59f111f1,
    0x923f82a4,
    0xab1c5ed5,
    0xd807aa98,
    0x12835b01,
    0x243185be,
    0x550c7dc3,
    0x72be5d74,
    0x80deb1fe,
    0x9bdc06a7,
    0xc19bf174,
    0xe49b69c1,
    0xefbe4786,
    0x0fc19dc6,
    0x240ca1cc,
    0x2de92c6f,
    0x4a7484aa,
    0x5cb0a9dc,
    0x76f988da,
    0x983e5152,
    0xa831c66d,
    0xb00327c8,
    0xbf597fc7,
    0xc6e00bf3,
    0xd5a79147,
    0x06ca6351,
    0x14292967,
    0x27b70a85,
    0x2e1b2138,
    0x4d2c6dfc,
    0x53380d13,
    0x650a7354,
    0x766a0abb,
    0x81c2c92e,
    0x92722c85,
    0xa2bfe8a1,
    0xa81a664b,
    0xc24b8b70,
    0xc76c51a3,
    0xd192e819,
    0xd6990624,
    0xf40e3585,
    0x106aa070,
    0x19a4c116,
    0x1e376c08,
    0x2748774c,
    0x34b0bcb5,
    0x391c0cb3,
    0x4ed8aa4a,
    0x5b9cca4f,
    0x682e6ff3,
    0x748f82ee,
    0x78a5636f,
    0x84c87814,
    0x8cc70208,
    0x90befffa,
    0xa4506ceb,
    0xbef9a3f7,
    0xc67178f2,
  ];

  final Uint8List _buffer = Uint8List(64);
  final Uint32List _w = Uint32List(64);
  int _bufferLength = 0;
  int _totalBytes = 0;
  int _h0 = 0x6a09e667;
  int _h1 = 0xbb67ae85;
  int _h2 = 0x3c6ef372;
  int _h3 = 0xa54ff53a;
  int _h4 = 0x510e527f;
  int _h5 = 0x9b05688c;
  int _h6 = 0x1f83d9ab;
  int _h7 = 0x5be0cd19;

  void add(List<int> chunk) {
    var offset = 0;
    _totalBytes += chunk.length;
    while (offset < chunk.length) {
      final remaining = 64 - _bufferLength;
      final available = chunk.length - offset;
      final copy = available < remaining ? available : remaining;
      _buffer.setRange(_bufferLength, _bufferLength + copy, chunk, offset);
      _bufferLength += copy;
      offset += copy;
      if (_bufferLength == 64) {
        _processBlock();
        _bufferLength = 0;
      }
    }
  }

  String digestHex() {
    final bitLength = _totalBytes * 8;
    _buffer[_bufferLength++] = 0x80;
    if (_bufferLength > 56) {
      _buffer.fillRange(_bufferLength, 64, 0);
      _processBlock();
      _bufferLength = 0;
    }
    _buffer.fillRange(_bufferLength, 56, 0);
    // Write 64-bit big-endian bit length safely without JS 32-bit shift truncation.
    final highBits = bitLength ~/ 0x100000000;
    final lowBits = bitLength & _mask32;
    _writeUint32(_buffer, 56, highBits);
    _writeUint32(_buffer, 60, lowBits);
    _processBlock();

    final words = <int>[_h0, _h1, _h2, _h3, _h4, _h5, _h6, _h7];
    final out = StringBuffer();
    for (final word in words) {
      out.write((word & _mask32).toRadixString(16).padLeft(8, '0'));
    }
    return out.toString();
  }

  void _processBlock() {
    for (var i = 0; i < 16; i += 1) {
      final j = i * 4;
      _w[i] =
          ((_buffer[j] << 24) |
              (_buffer[j + 1] << 16) |
              (_buffer[j + 2] << 8) |
              _buffer[j + 3]) &
          _mask32;
    }
    for (var i = 16; i < 64; i += 1) {
      final w15 = _w[i - 15];
      final w2 = _w[i - 2];
      final s0 = _rotr(w15, 7) ^ _rotr(w15, 18) ^ (w15 >>> 3);
      final s1 = _rotr(w2, 17) ^ _rotr(w2, 19) ^ (w2 >>> 10);
      _w[i] = (_w[i - 16] + s0 + _w[i - 7] + s1) & _mask32;
    }

    var a = _h0;
    var b = _h1;
    var c = _h2;
    var d = _h3;
    var e = _h4;
    var f = _h5;
    var g = _h6;
    var h = _h7;

    for (var i = 0; i < 64; i += 1) {
      final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final ch = (e & f) ^ ((~e & _mask32) & g);
      final temp1 = (h + s1 + ch + _k[i] + _w[i]) & _mask32;
      final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & _mask32;

      h = g;
      g = f;
      f = e;
      e = (d + temp1) & _mask32;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & _mask32;
    }

    _h0 = (_h0 + a) & _mask32;
    _h1 = (_h1 + b) & _mask32;
    _h2 = (_h2 + c) & _mask32;
    _h3 = (_h3 + d) & _mask32;
    _h4 = (_h4 + e) & _mask32;
    _h5 = (_h5 + f) & _mask32;
    _h6 = (_h6 + g) & _mask32;
    _h7 = (_h7 + h) & _mask32;
  }

  static int _rotr(int value, int bits) {
    final v = value & _mask32;
    return ((v >>> bits) | (v << (32 - bits))) & _mask32;
  }

  static void _writeUint32(Uint8List target, int offset, int value) {
    target[offset] = (value >>> 24) & 0xff;
    target[offset + 1] = (value >>> 16) & 0xff;
    target[offset + 2] = (value >>> 8) & 0xff;
    target[offset + 3] = value & 0xff;
  }
}
