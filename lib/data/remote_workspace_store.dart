// 远程工作区（SSH）持久化存储 —— 照一代 RemoteWorkspaceStore.kt 平移。
//   /新项目Agent 更换后端版/app/src/main/java/com/agentpad/workspace/
//     data/RemoteWorkspaceStore.kt
//
// 凭据（password / privateKey / passphrase）用 XOR 混淆 + Base64 存
// SharedPreferences，避免明文裸奔；与一代格式一致，不是真加密。
// hostKeyFingerprint 是首次连接时用户确认并记住的 OpenSSH 指纹（SHA256:...）。
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

enum RemoteAuthType { password, privateKey }

class RemoteWorkspaceConfig {
  const RemoteWorkspaceConfig({
    required this.host,
    this.port = 22,
    required this.username,
    this.authType = RemoteAuthType.password,
    this.password = '',
    this.privateKey = '',
    this.passphrase = '',
    this.remoteDir = '.',
    this.hostKeyFingerprint = '',
  });

  final String host;
  final int port;
  final String username;
  final RemoteAuthType authType;
  final String password;
  final String privateKey;
  final String passphrase;
  final String remoteDir;
  final String hostKeyFingerprint;

  String get address => '$username@$host:$port';

  RemoteWorkspaceConfig copyWith({
    String? host,
    int? port,
    String? username,
    RemoteAuthType? authType,
    String? password,
    String? privateKey,
    String? passphrase,
    String? remoteDir,
    String? hostKeyFingerprint,
  }) =>
      RemoteWorkspaceConfig(
        host: host ?? this.host,
        port: port ?? this.port,
        username: username ?? this.username,
        authType: authType ?? this.authType,
        password: password ?? this.password,
        privateKey: privateKey ?? this.privateKey,
        passphrase: passphrase ?? this.passphrase,
        remoteDir: remoteDir ?? this.remoteDir,
        hostKeyFingerprint: hostKeyFingerprint ?? this.hostKeyFingerprint,
      );

  Map<String, dynamic> toJson() => {
        'host': host,
        'port': port,
        'username': username,
        'auth_type': authType.name,
        'password': RemoteWorkspaceStore.obfuscate(password),
        'private_key': RemoteWorkspaceStore.obfuscate(privateKey),
        'passphrase': RemoteWorkspaceStore.obfuscate(passphrase),
        'remote_dir': remoteDir,
        'host_key_fingerprint': hostKeyFingerprint,
      };

  static RemoteWorkspaceConfig fromJson(Map<String, dynamic> m) =>
      RemoteWorkspaceConfig(
        host: (m['host'] as String?) ?? '',
        port: (m['port'] as num?)?.toInt() ?? 22,
        username: (m['username'] as String?) ?? '',
        authType: (m['auth_type'] as String?) == 'privateKey'
            ? RemoteAuthType.privateKey
            : RemoteAuthType.password,
        password: RemoteWorkspaceStore.deobfuscate(m['password'] as String?),
        privateKey: RemoteWorkspaceStore.deobfuscate(m['private_key'] as String?),
        passphrase: RemoteWorkspaceStore.deobfuscate(m['passphrase'] as String?),
        remoteDir: (m['remote_dir'] as String?) ?? '.',
        hostKeyFingerprint: (m['host_key_fingerprint'] as String?) ?? '',
      );
}

class RemoteWorkspace {
  const RemoteWorkspace({
    required this.id,
    required this.name,
    required this.config,
  });

  final String id;
  final String name;
  final RemoteWorkspaceConfig config;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'config': config.toJson(),
      };

  static RemoteWorkspace fromJson(Map<String, dynamic> m) => RemoteWorkspace(
        id: (m['id'] as String?) ?? '',
        name: (m['name'] as String?) ?? '',
        config: RemoteWorkspaceConfig.fromJson(
          (m['config'] as Map?)?.cast<String, dynamic>() ?? const {},
        ),
      );
}

class RemoteWorkspaceStore {
  RemoteWorkspaceStore._();
  static final RemoteWorkspaceStore instance = RemoteWorkspaceStore._();

  static const _keyList = 'remote_workspaces_list_v1';
  static const _obfuscationKey = 'AgentPad-RemoteWorkspace-v1';

  static String newId() =>
      DateTime.now().microsecondsSinceEpoch.toString() +
      '-' +
      Random().nextInt(1 << 30).toRadixString(16);

  static String defaultName(RemoteWorkspaceConfig c) =>
      c.host.isNotEmpty ? c.host : '远程工作区';

  /// 与一代一致的 XOR + Base64 混淆（只防明文裸奔，不作安全承诺）。
  static String obfuscate(String plain) {
    if (plain.isEmpty) return '';
    final bytes = utf8.encode(plain);
    final key = utf8.encode(_obfuscationKey);
    final out = Uint8List(bytes.length);
    for (var i = 0; i < bytes.length; i++) {
      out[i] = bytes[i] ^ key[i % key.length];
    }
    return base64Encode(out);
  }

  static String deobfuscate(String? cipher) {
    if (cipher == null || cipher.isEmpty) return '';
    try {
      final bytes = base64Decode(cipher);
      final key = utf8.encode(_obfuscationKey);
      final out = Uint8List(bytes.length);
      for (var i = 0; i < bytes.length; i++) {
        out[i] = bytes[i] ^ key[i % key.length];
      }
      return utf8.decode(out);
    } catch (_) {
      return '';
    }
  }

  Future<List<RemoteWorkspace>> list() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_keyList);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final arr = jsonDecode(raw);
      if (arr is! List) return const [];
      return arr
          .whereType<Map>()
          .map((m) => RemoteWorkspace.fromJson(m.cast<String, dynamic>()))
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Future<RemoteWorkspace?> find(String id) async {
    final all = await list();
    for (final w in all) {
      if (w.id == id) return w;
    }
    return null;
  }

  Future<void> save(RemoteWorkspace ws) async {
    final all = await list();
    final idx = all.indexWhere((w) => w.id == ws.id);
    final next = List<RemoteWorkspace>.from(all);
    if (idx >= 0) {
      next[idx] = ws;
    } else {
      next.add(ws);
    }
    await _write(next);
  }

  Future<void> delete(String id) async {
    final all = await list();
    await _write(all.where((w) => w.id != id).toList());
  }

  Future<void> trustHostKey(String id, String fingerprint) async {
    final ws = await find(id);
    if (ws == null) return;
    await save(RemoteWorkspace(
      id: ws.id,
      name: ws.name,
      config: ws.config.copyWith(hostKeyFingerprint: fingerprint),
    ));
  }

  Future<void> _write(List<RemoteWorkspace> all) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(
      _keyList,
      jsonEncode(all.map((w) => w.toJson()).toList()),
    );
  }
}

// end
