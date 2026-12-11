// 多 rootfs 系统管理器 —— 对标一代 DistroManager + 二代终端 profile 思路，
// 但更开放：预制两种 + URL 下载/绝对路径登记 + AI 可增删切 + libc/架构自动识别。
//
// 【存储布局（私有目录内部 ext4，只有这里能建软链）】
//   <appSupport>/systems/<id>/     每个系统一个独立 rootfs
//   prefs: active_system_id / systems_json（用户/AI 自建系统元数据）
//
// 【切换系统 = 改一个字符串】不做软链（Android F2FS/SELinux 下 createSymbolicLink 必失败），
//   ProotTerminal.rootfsPath 读 activeDir()，改完下一条命令走新系统。
//
// 【libc 识别】解压后扫 lib/ld-musl-*.so（musl）/ lib/ld-linux*.so（glibc）
//   + 包管理器兜底（apk=musl / dpkg=glibc）。
// 【架构识别】读真实 ELF（bin/sh 或 usr/bin/dash）的 e_machine（offset 18）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ffi' show Abi;

import 'package:shared_preferences/shared_preferences.dart';

/// 一个可安装/已安装的终端执行系统。
class Distro {
  const Distro({
    required this.id,
    required this.label,
    required this.desc,
    this.url = '',
    this.kind = 'tar.gz',
    this.builtin = false,
    this.libc = '未知',
    this.arch = '未知',
  });

  final String id;
  final String label;
  final String desc;

  /// 下载地址（内置/URL 系统有；绝对路径系统为空）。
  final String url;

  /// 包格式：tar.gz / tar.xz / tar / dir（现成目录）。
  final String kind;

  /// 内置系统不可删除。
  final bool builtin;

  /// glibc / musl / 未知（安装后自动识别）。
  final String libc;

  /// arm64 / arm32 / x86_64 / x86 / 未知。
  final String arch;

  Map<String, dynamic> toJson() => {
        'id': id, 'label': label, 'desc': desc, 'url': url,
        'kind': kind, 'builtin': false, 'libc': libc, 'arch': arch,
      };

  static Distro fromJson(Map m) => Distro(
        id: '${m['id'] ?? ''}',
        label: '${m['label'] ?? m['id'] ?? ''}',
        desc: '${m['desc'] ?? ''}',
        url: '${m['url'] ?? ''}',
        kind: '${m['kind'] ?? 'tar.gz'}',
        libc: '${m['libc'] ?? '未知'}',
        arch: '${m['arch'] ?? '未知'}',
      );
}

/// libc 类型。
enum LibcKind { glibc, musl, unknown }

/// 多系统管理器单例。先 init(appSupportDir) 再使用。
class DistroManager {
  DistroManager._();
  static final DistroManager instance = DistroManager._();

  static const _kActive = 'active_system_id_v1';
  static const _kSystems = 'systems_json_v1';
  static const _defaultId = 'cocoon-debian';

  String _baseDir = '';
  bool _loaded = false;

  Future<void> init(String appSupportDir) async {
    _baseDir = appSupportDir;
    _loaded = true;
    await _migrateLegacy();
  }

  bool get isReady => _loaded;

  /// 内置默认系统的 id（同步，供下载页等对齐安装/检测目录用）。
  String get defaultSystemId => _defaultId;

  /// systems 根目录。
  String get systemsDir => '$_baseDir/systems';

  /// 某系统 rootfs 目录。
  String systemDir(String id) => '$systemsDir/$id';

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  /// 【对齐二代】默认系统 id —— 只决定**新建终端窗口**用哪个系统，
  /// 不影响任何已存在的窗口（每个窗口建时绑定自己的 distroId，一辈子不变）。
  /// 二代没有全局 setActive：系统绑在窗口上，切系统=开新窗口。
  Future<String> defaultId() async {
    final v = (await _prefs).getString(_kActive) ?? _defaultId;
    return v.trim().isEmpty ? _defaultId : v;
  }

  /// 默认系统的 rootfs 绝对路径（新建窗口时用它）。
  Future<String> defaultRootfs() async => rootfsOf(await defaultId());

  /// 设置默认系统（只影响后续新建窗口；已存在的窗口不受影响）。
  /// 校验已安装；要"切换"请让 AI 用新系统开一个新窗口。
  Future<void> setDefault(String id) async {
    final d = await find(id);
    if (d == null) throw Exception('未知系统：$id');
    if (!await isInstalledAsync(id)) throw Exception('「${d.label}」尚未安装');
    await (await _prefs).setString(_kActive, id);
  }

  /// 预制系统（对标二代两个内置 profile，但这是完整 rootfs）。
  List<Distro> builtins() => const [
        Distro(
          id: _defaultId,
          label: 'Cocoon AI OS（Debian · glibc）',
          desc: '默认系统。Debian 13 二创，apt/dpkg，预装 Python/Node/gcc。'
              '兼容绝大多数 glibc 二进制；体积较大（约 225MB 包）。',
          url: 'https://share.feijipan.com/s/BZfIyP1c',
          kind: 'tar.gz',
          builtin: true,
          libc: 'glibc',
        ),
        Distro(
          id: 'alpine-musl',
          label: 'Alpine（musl · 轻量）',
          desc: 'musl + busybox，apk 包管理，约 3MB 包，启动快、体积小。'
              '注意 glibc 预编译二进制（如 dsh/部分工具链）不通用。',
          url: 'https://mirrors.aliyun.com/alpine/v3.19/releases/aarch64/alpine-minirootfs-3.19.0-aarch64.tar.gz',
          kind: 'tar.gz',
          builtin: true,
          libc: 'musl',
        ),
      ];

  /// 用户/AI 自建系统（从 prefs 读）。
  Future<List<Distro>> custom() async {
    final raw = (await _prefs).getString(_kSystems);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final d = jsonDecode(raw);
      if (d is! List) return const [];
      return d
          .whereType<Map>()
          .map((e) => Distro.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// 全部系统：内置在前，自建在后。
  Future<List<Distro>> all() async => [...builtins(), ...await custom()];

  Future<Distro?> find(String id) async {
    for (final d in await all()) {
      if (d.id == id) return d;
    }
    return null;
  }

  /// 是否已安装（有标记 + 真实 shell）。
  /// 注意：这里同步版本只查标准目录；dir 系统（绝对路径）由 [isInstalledAsync] 查。
  bool isInstalled(String id) {
    final root = systemDir(id);
    if (!Directory(root).existsSync()) return false;
    final marker = File('$root/.distro-installed');
    if (!marker.existsSync()) return false;
    for (final p in ['bin/sh', 'bin/busybox', 'usr/bin/dash', 'bin/bash', 'usr/bin/bash']) {
      final f = File('$root/$p');
      if (f.existsSync()) return true;
    }
    return false;
  }

  /// 异步版：先解析 dir 系统的绝对路径，再判真实 shell。
  Future<bool> isInstalledAsync(String id) async {
    final root = await rootfsOf(id);
    if (!Directory(root).existsSync()) return false;
    for (final p in ['bin/sh', 'bin/busybox', 'usr/bin/dash', 'bin/bash', 'usr/bin/bash']) {
      if (File('$root/$p').existsSync()) return true;
    }
    return false;
  }

  Future<bool> defaultInstalled() async => isInstalledAsync(await defaultId());

  /// 有没有任意系统已安装。
  Future<bool> anyInstalled() async {
    for (final d in await all()) {
      if (isInstalled(d.id)) return true;
    }
    return false;
  }

  /// 打安装标记 + 识别 libc/arch + 补关键软链/DNS。
  Future<void> markInstalled(String id, {String? libc, String? arch}) async {
    final root = systemDir(id);
    final d = await find(id);
    final detectedLibc = libc ?? detectLibc(root).name;
    final detectedArch = arch ?? detectArch(root);
    File('$root/.distro-installed').writeAsStringSync(
        'id=$id\nlibc=$detectedLibc\narch=$detectedArch\n');
    // 权限兜底（chmod +x，避免 FileMode 位运算的类型问题）
    try {
      await Process.run('chmod', [
        '+x',
        for (final p in ['bin/sh', 'bin/busybox', 'usr/bin/dash', 'bin/bash'])
          if (File('$root/$p').existsSync()) '$root/$p',
      ]);
    } catch (_) {}
    // musl/Alpine 补 apk 源 + DNS
    if (detectedLibc == 'musl' || id.startsWith('alpine')) {
      try {
        final repos = File('$root/etc/apk/repositories');
        repos.parent.createSync(recursive: true);
        if (!repos.existsSync() || repos.readAsStringSync().trim().isEmpty) {
          repos.writeAsStringSync(
              'https://mirrors.aliyun.com/alpine/v3.19/main\n'
              'https://mirrors.aliyun.com/alpine/v3.19/community\n');
        }
      } catch (_) {}
    }
    try {
      final r = File('$root/etc/resolv.conf');
      r.parent.createSync(recursive: true);
      if (!r.existsSync() || r.readAsStringSync().trim().isEmpty) {
        r.writeAsStringSync('nameserver 119.29.29.29\n'
            'nameserver 1.12.12.12\nnameserver 223.5.5.5\n');
      }
    } catch (_) {}
    // 第一个装好的系统自动成为"新建窗口的默认系统"（不影响存量窗口）
    if (!await anyOtherInstalled(id)) {
      await (await _prefs).setString(_kActive, id);
    }
    _updateDistroMeta(id, libc: detectedLibc, arch: detectedArch);
  }

  Future<bool> anyOtherInstalled(String except) async {
    for (final d in await all()) {
      if (d.id != except && isInstalled(d.id)) return true;
    }
    return false;
  }

  /// 登记一个新系统（URL 下载 或 现成绝对路径目录）。
  /// [absRoot] 非空时直接登记现成目录（kind=dir，不下载）；否则用 [url]。
  Future<Distro> addSystem({
    required String label,
    String url = '',
    String absRoot = '',
    String desc = '',
    String? libc,
    String? arch,
  }) async {
    String id;
    String kind;
    String realUrl = url.trim();
    String root = absRoot.trim();

    if (root.isNotEmpty) {
      // 现成绝对路径目录：不下载，登记为一个 dir 系统
      final dir = Directory(root);
      if (!dir.existsSync()) throw Exception('目录不存在：$root');
      final detectedLibc = libc ?? detectLibc(root).name;
      final detectedArch = arch ?? detectArch(root);
      id = 'dir-' + _hash(root);
      kind = 'dir';
      // 复制/软链到 systems/<id>？绝对路径系统直接用原目录，标记写进去
      // 但标记要写进用户目录可能无权限 → 用 prefs 记录 installed 覆盖
      final d = Distro(
        id: id, label: label.isEmpty ? dir.path.split(Platform.pathSeparator).last : label,
        desc: desc, url: '', kind: 'dir', libc: detectedLibc, arch: detectedArch,
      );
      await _saveCustom(d, installedDir: root);
      return d;
    }

    if (realUrl.isEmpty) throw Exception('请提供下载链接或绝对路径根目录');
    if (!realUrl.startsWith('http://') && !realUrl.startsWith('https://')) {
      throw Exception('链接必须以 http(s):// 开头');
    }
    kind = realUrl.toLowerCase().endsWith('.tar.xz') || realUrl.toLowerCase().endsWith('.txz')
        ? 'tar.xz'
        : realUrl.toLowerCase().endsWith('.tar')
            ? 'tar'
            : 'tar.gz';
    id = 'url-' + _hash(realUrl);
    final d = Distro(
      id: id,
      label: label.isEmpty ? _urlFileName(realUrl) : label,
      desc: desc,
      url: realUrl,
      kind: kind,
      libc: libc ?? '未知',
      arch: arch ?? '未知',
    );
    await _saveCustom(d);
    return d;
  }

  /// 现成目录系统的实际 rootfs 路径（普通系统 = systemDir，dir 系统 = 记录的绝对路径）。
  Future<String> rootfsOf(String id) async {
    final dirs = await _dirOverrides();
    if (dirs.containsKey(id)) return dirs[id]!;
    return systemDir(id);
  }

  /// 默认系统的实际 rootfs 路径（新建窗口用）。
  Future<String> defaultRootfsPath() async => rootfsOf(await defaultId());

  /// 删除系统：清目录 + 清登记 + 若它是默认系统则回退到别的已装系统。
  /// 注意：只调整"默认"指针，正在使用该系统的存量窗口不受影响（它们绑定自己的 rootfs）。
  Future<void> removeSystem(String id) async {
    final d = await find(id);
    if (d == null) throw Exception('未知系统：$id');
    if (d.builtin) throw Exception('预制系统不可删除');
    if (await defaultId() == id) {
      String? fallback;
      for (final x in await all()) {
        if (x.id != id && await isInstalledAsync(x.id)) { fallback = x.id; break; }
      }
      if (fallback != null) {
        await (await _prefs).setString(_kActive, fallback);
      }
      // 没有其它系统也不阻塞删除：存量窗口照常用，只是以后新建窗口会回退到内置默认。
    }
    try { Directory(systemDir(id)).deleteSync(recursive: true); } catch (_) {}
    await _removeCustom(id);
  }

  // ---------------- libc / arch 识别 ----------------

  LibcKind detectLibc(String root) {
    try {
      final d = Directory(root);
      if (!d.existsSync()) return LibcKind.unknown;
      // musl 动态链接器
      for (final dir in ['lib', 'usr/lib']) {
        final dd = Directory('$root/$dir');
        if (dd.existsSync()) {
          for (final f in dd.listSync(followLinks: false)) {
            final n = f is File ? _fileName(f.path) : '';
            if (n.startsWith('ld-musl-')) return LibcKind.musl;
            if (n.startsWith('ld-linux') || n.startsWith('ld-2.')) return LibcKind.glibc;
          }
        }
      }
    } catch (_) {}
    // 包管理器兜底
    if (File('$root/sbin/apk').existsSync() || File('$root/usr/bin/apk').existsSync()) {
      return LibcKind.musl;
    }
    if (File('$root/usr/bin/dpkg').existsSync() || File('$root/bin/dpkg').existsSync()) {
      return LibcKind.glibc;
    }
    return LibcKind.unknown;
  }

  /// 读真实 ELF 的 e_machine（offset 18, 2 字节 LE）判断架构。
  String detectArch(String root) {
    for (final rel in ['bin/sh', 'usr/bin/dash', 'bin/busybox', 'usr/bin/bash', 'bin/bash']) {
      final f = File('$root/$rel');
      if (!f.existsSync()) continue;
      try {
        final raf = f.openSync();
        final buf = List<int>.filled(20, 0);
        final n = raf.readIntoSync(buf);
        raf.closeSync();
        if (n < 20 || buf[0] != 0x7f || buf[1] != 0x45 || buf[2] != 0x4c || buf[3] != 0x46) {
          continue; // 不是 ELF（可能是软链/脚本）
        }
        final machine = buf[18] | (buf[19] << 8);
        return switch (machine) {
          0xB7 => 'arm64',
          0x28 => 'arm32',
          0x3E => 'x86_64',
          0x03 => 'x86',
          _ => '未知($machine)',
        };
      } catch (_) {}
    }
    // 兜底：按当前设备 ABI（下载时按 ABI 挑包，一般一致）
    return currentArch;
  }

  /// 当前设备架构 key。
  String get currentArch {
    final a = Abi.current();
    if (a == Abi.androidArm64) return 'arm64';
    if (a == Abi.androidArm) return 'arm32';
    if (a == Abi.androidX64) return 'x86_64';
    return '未知';
  }

  /// 架构是否与本机匹配。
  bool archMatches(String arch) =>
      arch == currentArch || arch == '未知' || arch.startsWith('未知');

  // ---------------- 内部持久化 ----------------

  Future<void> _saveCustom(Distro d, {String? installedDir}) async {
    final list = (await custom()).where((x) => x.id != d.id).toList()..add(d);
    await (await _prefs).setString(
        _kSystems, jsonEncode(list.map((x) => x.toJson()).toList()));
    if (installedDir != null) {
      final dirs = await _dirOverrides();
      dirs[d.id] = installedDir;
      await (await _prefs).setString(_kDirs, jsonEncode(dirs));
    }
  }

  Future<void> _removeCustom(String id) async {
    final list = (await custom()).where((x) => x.id != id).toList();
    await (await _prefs).setString(
        _kSystems, jsonEncode(list.map((x) => x.toJson()).toList()));
    final dirs = await _dirOverrides();
    dirs.remove(id);
    await (await _prefs).setString(_kDirs, jsonEncode(dirs));
  }

  static const _kDirs = 'system_dir_overrides_v1';

  Future<Map<String, String>> _dirOverrides() async {
    final raw = (await _prefs).getString(_kDirs);
    if (raw == null || raw.isEmpty) return {};
    try {
      final d = jsonDecode(raw);
      if (d is! Map) return {};
      return d.map((k, v) => MapEntry('$k', '$v'));
    } catch (_) {
      return {};
    }
  }

  Future<void> _updateDistroMeta(String id, {String? libc, String? arch}) async {
    final list = await custom();
    final idx = list.indexWhere((x) => x.id == id);
    if (idx < 0) return; // 内置系统不存 meta
    final old = list[idx];
    list[idx] = Distro(
      id: old.id, label: old.label, desc: old.desc, url: old.url, kind: old.kind,
      libc: libc ?? old.libc, arch: arch ?? old.arch,
    );
    await (await _prefs).setString(
        _kSystems, jsonEncode(list.map((x) => x.toJson()).toList()));
  }

  /// 旧版单 rootfs 抢先认领为默认系统（不搬文件，只打标记）。
  Future<void> _migrateLegacy() async {
    final legacy = Directory('$_baseDir/rootfs');
    final target = Directory(systemDir(_defaultId));
    if (!legacy.existsSync() || target.existsSync()) return;
    if (!File('${legacy.path}/usr/bin/dash').existsSync() &&
        !File('${legacy.path}/bin/sh').existsSync()) return;
    try {
      target.parent.createSync(recursive: true);
      legacy.renameSync(target.path);
      File('${target.path}/.distro-installed').writeAsStringSync(
          'id=$_defaultId\nmigrated=legacy\n');
      await (await _prefs).setString(_kActive, _defaultId);
    } catch (_) {}
  }

  String _hash(String s) => s.hashCode.toUnsigned(32).toRadixString(16);
  String _fileName(String p) => p.split(Platform.pathSeparator).last;
  String _urlFileName(String url) => url.split('?').first.split('/').last.isEmpty
      ? '自定义系统'
      : url.split('?').first.split('/').last;
}