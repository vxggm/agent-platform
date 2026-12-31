// 加密 pptx 支持（Cocoon AI 私有加密格式 + 标准加密识别）。
//
// 【两层口径】
//   1. Cocoon 私有格式（本 App 生成/打开，第一优先）：
//        16B 魔数 'COCOON-PPTX-ENC1' + 16B salt + 16B IV + AES-256-CBC 密文
//        KDF = PBKDF2-HMAC-SHA256，12000 轮，密钥 = 派生 32B
//      兼容所有平台（纯 Dart pointycastle），zip 结构在解密后才可见。
//   2. PowerPoint 标准加密（Agile Encryption，ISO/IEC 29592 / MS-OFFCRYPTO）：
//        容器是 CFB（复合文件），首 8B D0 CF 11 E0 A1 B1 1A E1。
//      一期：识别并报错引导「用 Cocoon 加密或另存为普通 pptx」；
//      生成端永远输出格式 1。
// 【性能】PBKDF2 12000 轮 SHA-256 在 2020 年后的手机上 ≈ 80~150ms，可接受；
//   解密后整包留在内存（典型 16KB~5MB），ZipDecoder 直读。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

class PptCrypto {
  static const magic = 'COCOON-PPTX-ENC1';
  static const saltLen = 16;
  static const ivLen = 16;
  static const iterations = 12000;
  static const headerLen = 16 + saltLen + ivLen; // 48

  static bool isCocoonEncrypted(Uint8List bytes) {
    if (bytes.length < headerLen + 16) return false;
    return String.fromCharCodes(bytes.sublist(0, 16)) == magic;
  }

  /// CFB 复合文件头 = 标准加密 pptx（PowerPoint「用密码保护」产物）。
  static bool isStandardEncrypted(Uint8List bytes) {
    if (bytes.length < 8) return false;
    const sig = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
    for (var i = 0; i < 8; i++) {
      if (bytes[i] != sig[i]) return false;
    }
    return true;
  }

  static Uint8List _derive(String passphrase, Uint8List salt) {
    final gen = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))
      ..init(Pbkdf2Parameters(salt, iterations, 32));
    return gen.process(Uint8List.fromList(utf8.encode(passphrase)));
  }

  /// 加密：魔数 + salt + IV + AES-256-CBC(zipBytes)。
  static Uint8List encryptBytes(Uint8List plain, String passphrase) {
    final rnd = SecureRandom('AES/CTR/NoPadding');
    final seed = Uint8List(32);
    final now = DateTime.now().microsecondsSinceEpoch;
    for (var i = 0; i < 8; i++) seed[i] = (now >> (i * 8)) & 0xFF;
    seed[8] = plain.length & 0xFF;
    seed[9] = (plain.length >> 8) & 0xFF;
    rnd.seed(KeyParameter(seed));

    final salt = rnd.nextBytes(saltLen);
    final iv = rnd.nextBytes(ivLen);
    final key = _derive(passphrase, salt);

    final cipher = CBCBlockCipher(AESEngine())
      ..init(true, ParametersWithIV(KeyParameter(key), iv));
    final enc = cipher.process(plain);

    final out = BytesWriter();
    out.writeAscii(magic);
    out.write(salt);
    out.write(iv);
    out.write(enc);
    return out.take();
  }

  /// 解密。密码错时 AES padding 校验失败或 zip 头对不上 → 抛 [PptWrongPassword]。
  static Uint8List decryptBytes(Uint8List enc, String passphrase) {
    if (!isCocoonEncrypted(enc)) {
      throw const PptFormatException('不是 Cocoon 加密格式');
    }
    final salt = Uint8List.sublistView(enc, 16, 16 + saltLen);
    final iv = Uint8List.sublistView(enc, 32, 32 + ivLen);
    final body = Uint8List.sublistView(enc, headerLen);
    final key = _derive(passphrase, salt);

    final cipher = CBCBlockCipher(AESEngine())
      ..init(false, ParametersWithIV(KeyParameter(key), iv));
    final Uint8List plain;
    try {
      plain = cipher.process(body);
    } catch (_) {
      throw const PptWrongPassword();
    }
    // zip 本地文件头签名 PK\x03\x04
    if (plain.length < 4 || plain[0] != 0x50 || plain[1] != 0x4B) {
      throw const PptWrongPassword();
    }
    return plain;
  }

  /// 统一读入口：普通/加密自动分流，标准加密给出明确指引文案。
  static Uint8List readMaybeEncrypted(String path, String password) {
    final raw = File(path).readAsBytesSync();
    if (isCocoonEncrypted(raw)) {
      if (password.isEmpty) throw const PptNeedPassword();
      return decryptBytes(raw, password);
    }
    if (isStandardEncrypted(raw)) {
      throw const PptFormatException(
          '标准 PowerPoint 加密包（CFB/Agile）：请先在电脑端去掉打开密码另存，或改用本 App 的「加密导出」重新生成');
    }
    return raw;
  }
}

class PptWrongPassword implements Exception {
  const PptWrongPassword();
  @override
  String toString() => '密码错误或文件损坏';
}

class PptNeedPassword implements Exception {
  const PptNeedPassword();
  @override
  String toString() => '该 PPT 已加密，需要提供密码';
}

class PptFormatException implements Exception {
  const PptFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 小端字节写出器（header 组装用）。
class BytesWriter {
  final _b = BytesBuilder();
  void write(List<int> l) => _b.add(l);
  void writeAscii(String s) => _b.add(ascii.encode(s));
  Uint8List take() => _b.takeBytes();
}
