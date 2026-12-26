// 远程工作区设置页 —— 照一代 RemoteWorkspaceListPage + EditorPage 合并成单页。
// 手机与桌面自适应：手机单列堆叠；桌面（≥840）左右两栏（左列表 + 右编辑）。
// 支持新增/编辑/删除/测试连接/首次确认主机公钥指纹。
import 'package:flutter/material.dart';

import '../../agent/ssh_client.dart';
import '../../data/remote_workspace_store.dart';
import '../design/q_design.dart';

class RemoteWorkspacePage extends StatefulWidget {
  const RemoteWorkspacePage({super.key, this.onBack});
  final VoidCallback? onBack;

  @override
  State<RemoteWorkspacePage> createState() => _RemoteWorkspacePageState();
}

class _RemoteWorkspacePageState extends State<RemoteWorkspacePage> {
  final _store = RemoteWorkspaceStore.instance;
  List<RemoteWorkspace> _items = [];
  String? _selectedId;
  bool _loading = true;
  String? _status;

  // 编辑表单
  final _nameCtrl = TextEditingController();
  final _hostCtrl = TextEditingController();
  final _portCtrl = TextEditingController(text: '22');
  final _userCtrl = TextEditingController();
  final _dirCtrl = TextEditingController(text: '.');
  final _pwdCtrl = TextEditingController();
  final _keyCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  RemoteAuthType _authType = RemoteAuthType.password;
  String _hostKey = '';

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _userCtrl.dispose();
    _dirCtrl.dispose();
    _pwdCtrl.dispose();
    _keyCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _reload({String? select}) async {
    final all = await _store.list();
    if (!mounted) return;
    setState(() {
      _items = all;
      _loading = false;
      final target = select ?? _selectedId;
      if (target != null && all.any((w) => w.id == target)) {
        _fill(all.firstWhere((w) => w.id == target));
        _selectedId = target;
      } else if (all.isNotEmpty) {
        _fill(all.first);
        _selectedId = all.first.id;
      } else {
        _clearForm();
        _selectedId = null;
      }
    });
  }

  void _clearForm() {
    _nameCtrl.clear();
    _hostCtrl.clear();
    _portCtrl.text = '22';
    _userCtrl.clear();
    _dirCtrl.text = '.';
    _pwdCtrl.clear();
    _keyCtrl.clear();
    _passCtrl.clear();
    _authType = RemoteAuthType.password;
    _hostKey = '';
    _status = null;
  }

  void _fill(RemoteWorkspace ws) {
    _nameCtrl.text = ws.name;
    _hostCtrl.text = ws.config.host;
    _portCtrl.text = '${ws.config.port}';
    _userCtrl.text = ws.config.username;
    _dirCtrl.text = ws.config.remoteDir;
    _pwdCtrl.text = ws.config.password;
    _keyCtrl.text = ws.config.privateKey;
    _passCtrl.text = ws.config.passphrase;
    _authType = ws.config.authType;
    _hostKey = ws.config.hostKeyFingerprint;
    _status = null;
  }

  RemoteWorkspaceConfig _buildConfig() => RemoteWorkspaceConfig(
        host: _hostCtrl.text.trim(),
        port: int.tryParse(_portCtrl.text.trim()) ?? 22,
        username: _userCtrl.text.trim(),
        authType: _authType,
        password: _pwdCtrl.text,
        privateKey: _keyCtrl.text,
        passphrase: _passCtrl.text,
        remoteDir: _dirCtrl.text.trim().isEmpty ? '.' : _dirCtrl.text.trim(),
        hostKeyFingerprint: _hostKey,
      );

  Future<void> _save() async {
    final cfg = _buildConfig();
    if (cfg.host.isEmpty || cfg.username.isEmpty) {
      setState(() => _status = 'host 和 username 不能为空');
      return;
    }
    final id = _selectedId ?? RemoteWorkspaceStore.newId();
    final name = _nameCtrl.text.trim().isEmpty
        ? RemoteWorkspaceStore.defaultName(cfg)
        : _nameCtrl.text.trim();
    await _store.save(RemoteWorkspace(id: id, name: name, config: cfg));
    await _reload(select: id);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已保存远程工作区')),
      );
    }
  }

  Future<void> _delete() async {
    final id = _selectedId;
    if (id == null) return;
    await _store.delete(id);
    await _reload();
  }

  Future<void> _test({bool trustFirst = false}) async {
    final cfg = _buildConfig();
    if (cfg.host.isEmpty || cfg.username.isEmpty) {
      setState(() => _status = 'host 和 username 不能为空');
      return;
    }
    setState(() => _status = '正在连接 ${cfg.address} ...');
    try {
      var probeCfg = cfg;
      if (trustFirst && _hostKey.isNotEmpty) {
        probeCfg = cfg.copyWith(hostKeyFingerprint: _hostKey);
      }
      final probe = await SshConnection.probe(probeCfg);
      if (mounted) {
        setState(() {
          _hostKey = probe.hostKeyFingerprint;
          _status = '连接成功 · 指纹 ${probe.hostKeyFingerprint} · shell ${probe.shell} · 目录${probe.remoteDirExists ? '存在' : '不存在'}';
        });
      }
      if (_selectedId != null) {
        await _store.trustHostKey(_selectedId!, probe.hostKeyFingerprint);
      }
    } on SshUnknownHostKeyException catch (e) {
      if (mounted) {
        setState(() {
          _hostKey = e.fingerprint;
          _status = '首次连接，服务器指纹：${e.fingerprint}。点「测试并信任」确认保存。';
        });
      }
    } on SshHostKeyChangedException catch (e) {
      if (mounted) setState(() => _status = '⚠ 主机公钥已变更：$e');
    } catch (e) {
      if (mounted) setState(() => _status = '连接失败：$e');
    }
  }

  Widget _buildList() {
    return Card(
      margin: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
            child: Row(
              children: [
                Icon(Icons.dns_outlined, size: 17, color: AColors.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('已配置工作区',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AColors.ink)),
                ),
                QButton(
                  label: '新增',
                  style: QButtonStyle.outline,
                  onTap: () {
                    setState(() {
                      _selectedId = null;
                      _clearForm();
                    });
                  },
                ),
              ],
            ),
          ),
          if (_items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Center(
                child: Text('还没有远程工作区，点「新增」配置 SSH',
                    style: TextStyle(fontSize: 12, color: AColors.muted)),
              ),
            )
          else
            ..._items.map((w) => ListTile(
                  selected: w.id == _selectedId,
                  selectedTileColor: AColors.accentSoft,
                  leading: Icon(Icons.computer_outlined,
                      size: 18,
                      color: w.id == _selectedId ? AColors.accent : AColors.muted),
                  title: Text(w.name,
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AColors.ink)),
                  subtitle: Text('${w.config.address} · ${w.config.remoteDir}',
                      style: TextStyle(fontSize: 11, color: AColors.muted)),
                  trailing: w.config.hostKeyFingerprint.isNotEmpty
                      ? Icon(Icons.verified_user_outlined, size: 15, color: AColors.teal)
                      : Icon(Icons.help_outline, size: 15, color: AColors.amber),
                  onTap: () => setState(() {
                    _selectedId = w.id;
                    _fill(w);
                  }),
                )),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  Widget _field(String label, TextEditingController ctrl,
      {String hint = '', bool obscure = false, bool numeric = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: ctrl,
        obscureText: obscure,
        keyboardType: numeric ? TextInputType.number : TextInputType.text,
        style: TextStyle(fontSize: 13, color: AColors.ink),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    );
  }

  Widget _buildEditor() {
    return Card(
      margin: const EdgeInsets.all(12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _selectedId == null ? '新增远程工作区' : '编辑远程工作区',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AColors.ink),
            ),
            const SizedBox(height: 12),
            _field('名称（可选）', _nameCtrl, hint: '默认用 host'),
            Row(children: [
              Expanded(flex: 3, child: _field('主机 host', _hostCtrl, hint: '38.147.186.70')),
              const SizedBox(width: 8),
              Expanded(flex: 1, child: _field('端口', _portCtrl, numeric: true)),
            ]),
            _field('用户名', _userCtrl, hint: 'root'),
            _field('远程工作目录', _dirCtrl, hint: '/root/workspace'),
            Row(children: [
              Expanded(
                child: RadioListTile<RemoteAuthType>(
                  title: Text('密码', style: TextStyle(fontSize: 12, color: AColors.ink)),
                  value: RemoteAuthType.password,
                  groupValue: _authType,
                  onChanged: (v) => setState(() => _authType = v!),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              Expanded(
                child: RadioListTile<RemoteAuthType>(
                  title: Text('私钥', style: TextStyle(fontSize: 12, color: AColors.ink)),
                  value: RemoteAuthType.privateKey,
                  groupValue: _authType,
                  onChanged: (v) => setState(() => _authType = v!),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ]),
            if (_authType == RemoteAuthType.password)
              _field('密码', _pwdCtrl, hint: 'SSH 密码', obscure: true)
            else ...[
              _field('私钥 PEM 内容', _keyCtrl, hint: '-----BEGIN OPENSSH PRIVATE KEY-----'),
              _field('私钥口令（可选）', _passCtrl, obscure: true),
            ],
            if (_hostKey.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text('已信任指纹：$_hostKey',
                    style: TextStyle(fontSize: 11, color: AColors.teal)),
              ),
            if (_status != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_status!,
                    style: TextStyle(fontSize: 11.5, color: AColors.accent)),
              ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                QButton(label: '保存', onTap: _save),
                QButton(
                  label: '测试连接',
                  style: QButtonStyle.outline,
                  onTap: () => _test(),
                ),
                if (_hostKey.isNotEmpty)
                  QButton(
                    label: '测试并信任',
                    style: QButtonStyle.outline,
                    onTap: () => _test(trustFirst: true),
                  ),
                if (_selectedId != null)
                  QButton(
                    label: '删除',
                    style: QButtonStyle.outline,
                    onTap: _delete,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.of(context).size.width >= 840;
    return QScaffold(
      title: '远程工作区',
      subtitle: 'SSH · 给 AI 配远程服务器工具',
      onBack: widget.onBack,
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 320, child: _buildList()),
                    Expanded(child: _buildEditor()),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [_buildList(), _buildEditor()],
                ),
    );
  }
}