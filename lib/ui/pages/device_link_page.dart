// 设备互联页 —— 照二代 DeviceSpaceDiscoveryPanel 手机交互（一个主操作 + 二级技术入口）。
// 功能：发现设备 / 配对持久化 / 远程执行 / 文件互传 / 会话接力。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../service/device_link_ffi.dart';
import '../../service/device_link_rpc.dart';
import '../../service/device_link_service.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class DeviceLinkPage extends StatefulWidget {
  const DeviceLinkPage({super.key, this.onBack});
  final VoidCallback? onBack;

  @override
  State<DeviceLinkPage> createState() => _DeviceLinkPageState();
}

class _DeviceLinkPageState extends State<DeviceLinkPage> {
  final _svc = DeviceLinkService.instance;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _svc.init();
    _svc.addListener(_changed);
    _tick = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _svc.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _addDevice() async {
    await _svc.init();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _AddDeviceSheet(svc: _svc),
    );
  }

  void _more() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 10),
          Container(width: 36, height: 4,
              decoration: BoxDecoration(color: AColors.lineSoft,
                  borderRadius: BorderRadius.circular(99))),
          const SizedBox(height: 8),
          ListTile(
            leading: Icon(Icons.tune_rounded, color: AColors.accent),
            title: Text('设备名称', style: TextStyle(color: AColors.ink)),
            subtitle: Text(_svc.deviceName.isEmpty ? '未设置' : _svc.deviceName,
                style: TextStyle(color: AColors.muted, fontSize: 11)),
            onTap: () { Navigator.pop(context); _rename(); },
          ),
          ListTile(
            leading: Icon(Icons.info_outline, color: AColors.muted),
            title: Text('技术信息', style: TextStyle(color: AColors.ink)),
            onTap: () { Navigator.pop(context); _techInfo(); },
          ),
          const SizedBox(height: 12),
        ]),
      ),
    );
  }

  Future<void> _rename() async {
    final ctrl = TextEditingController(text: _svc.deviceName);
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '设备名称',
        content: TextField(controller: ctrl, autofocus: true,
            decoration: const InputDecoration(hintText: '对方会看到这个名字')),
        confirmText: '保存',
        onConfirm: () => Navigator.of(context).pop(true),
        onCancel: () => Navigator.of(context).pop(false),
      ),
    );
    if (ok == true) await _svc.rename(ctrl.text);
  }

  void _techInfo() {
    showDialog(
      context: context,
      builder: (_) => QDialog(
        title: '技术信息',
        message: '本机 ID: ${_svc.deviceId}\n'
            '发现状态: ${_svc.status}\n'
            'Rust 核心: ${_svc.rustReady ? "已加载" : "未加载"}\n'
            '发现: UDP $kLinkPort · RPC: TCP $kRpcPort（帧编解码由 Rust 负责）',
        confirmText: '知道了',
        onConfirm: () => Navigator.of(context).pop(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final paired = _svc.paired;
    return QScaffold(
      title: '设备互联',
      subtitle: '发现并连接附近的手机',
      onBack: widget.onBack,
      actions: [
        QIconButton(icon: Icons.more_horiz_rounded, tooltip: '更多',
            background: Colors.transparent, onTap: _more),
      ],
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
        children: [
          QStaggeredIn(
            index: 0,
            child: QCard(
              padding: const EdgeInsets.all(20),
              child: Column(children: [
                Container(width: 56, height: 56,
                    decoration: BoxDecoration(
                        color: AColors.accent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(16)),
                    child: Icon(Icons.devices_other_rounded, size: 28, color: AColors.accent)),
                const SizedBox(height: 14),
                Text('连接另一台手机', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AColors.ink)),
                const SizedBox(height: 6),
                Text('两台手机连同一个 WiFi，即可发现、配对、远程协作',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, height: 1.5, color: AColors.muted)),
                const SizedBox(height: 18),
                QButton(label: '添加设备', pill: true, expand: true, onTap: _addDevice),
              ]),
            ),
          ),
          const SizedBox(height: 20),
          QSectionTitle('已配对设备（${paired.length}）'),
          const SizedBox(height: 10),
          if (paired.isEmpty)
            QEmpty(icon: Icons.link_off_outlined, text: '还没有配对设备\n点「添加设备」配对一台')
          else
            for (var i = 0; i < paired.length; i++)
              QStaggeredIn(index: 1 + i, child: _pairedCard(paired[i])),
        ],
      ),
    );
  }

  Widget _pairedCard(PairedDevice p) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: QCard(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(width: 40, height: 40,
                decoration: BoxDecoration(color: AColors.success.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12)),
                child: Icon(Icons.phone_android, size: 20, color: AColors.success)),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(p.name, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AColors.ink)),
              const SizedBox(height: 3),
              Text('${p.ip}:${p.port}', style: TextStyle(fontSize: 11, color: AColors.muted)),
            ])),
            IconButton(icon: Icon(Icons.link_off, size: 18, color: AColors.danger),
                tooltip: '解除配对', onPressed: () async => await _svc.removePaired(p.id)),
          ]),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            QButton(label: '远程命令', style: QButtonStyle.tonal, onTap: () => _remoteExec(p)),
            QButton(label: '传文件', style: QButtonStyle.tonal, onTap: () => _sendFile(p)),
            QButton(label: '接力会话', style: QButtonStyle.outline, onTap: () => _handoff(p)),
          ]),
        ]),
      ),
    );
  }

  Future<void> _remoteExec(PairedDevice p) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '在对端执行命令',
        content: TextField(controller: ctrl, autofocus: true, maxLines: 2,
            decoration: const InputDecoration(hintText: '如: ls /sdcard')),
        confirmText: '执行',
        onConfirm: () => Navigator.pop(context, true),
        onCancel: () => Navigator.pop(context, false),
      ),
    );
    if (ok != true || ctrl.text.trim().isEmpty) return;
    showDialog(context: context, builder: (_) => const Center(child: CircularProgressIndicator()));
    final res = await _svc.remoteExec(p, ctrl.text.trim());
    if (mounted) Navigator.pop(context); // 关掉 loading
    if (!mounted) return;
    showDialog(context: context, builder: (_) => QDialog(
      title: res['ok'] == true ? '执行结果' : '执行失败',
      message: '${res['stdout'] ?? res['error'] ?? ''}',
      confirmText: '关闭', onConfirm: () => Navigator.pop(context),
    ));
  }

  Future<void> _sendFile(PairedDevice p) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '发送文件',
        message: '输入本机文件绝对路径（分片经 RPC 发送，Rust 状态机校验完整性）',
        content: TextField(controller: ctrl, autofocus: true,
            decoration: const InputDecoration(hintText: '/sdcard/Download/xxx.zip')),
        confirmText: '发送',
        onConfirm: () => Navigator.pop(context, true),
        onCancel: () => Navigator.pop(context, false),
      ),
    );
    if (ok != true) return;
    final path = ctrl.text.trim();
    final file = File(path);
    if (!await file.exists()) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('文件不存在')));
      return;
    }
    const chunkSize = 64 * 1024;
    final total = (await file.length() / chunkSize).ceil();
    final tid = 'tx-${DateTime.now().microsecondsSinceEpoch}';
    if (!dlTransferBegin(tid, total)) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('传输初始化失败（Rust 不可用）')));
      return;
    }
    final bytes = await file.readAsBytes();
    int sent = 0;
    for (var i = 0; i < total; i++) {
      final start = i * chunkSize;
      final end = (start + chunkSize > bytes.length) ? bytes.length : start + chunkSize;
      final chunkBase64 = base64Encode(bytes.sublist(start, end));
      final res = await _svc.callPeer(p, 'file_chunk', jsonEncode({
            'tid': tid, 'index': i, 'total': total,
            'name': file.uri.pathSegments.last, 'data': chunkBase64,
          }));
      if (res['ok'] == true) sent++;
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('文件发送完成：$sent/$total 块')));
  }

  Future<void> _handoff(PairedDevice p) async {
    // 会话接力：把"当前会话摘要"推给对端。这里用一个最简 payload，
    // 真正的会话序列化由 ChatController 提供后接入。
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '会话接力',
        message: '把当前对话的上下文摘要推送到「${p.name}」，在对端续聊？',
        confirmText: '推送',
        onConfirm: () => Navigator.pop(context, true),
        onCancel: () => Navigator.pop(context, false),
      ),
    );
    if (ok != true) return;
    final payload = jsonEncode({
      'from': _svc.deviceId,
      'ts': DateTime.now().millisecondsSinceEpoch,
      'handoff': true,
    });
    final done = await _svc.handoffSession(p, payload);
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(done ? '会话接力已推送' : '接力失败（对端未就绪）')));
  }
}

/// 发现 + 配对弹窗（照二代 _AddDeviceDialog：自动扫描 + 设备列表 + 配对）。
class _AddDeviceSheet extends StatefulWidget {
  const _AddDeviceSheet({required this.svc});
  final DeviceLinkService svc;

  @override
  State<_AddDeviceSheet> createState() => _AddDeviceSheetState();
}

class _AddDeviceSheetState extends State<_AddDeviceSheet> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    widget.svc.addListener(_onChanged);
    widget.svc.start();
    _tick = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    widget.svc.removeListener(_onChanged);
    widget.svc.stop();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _showPairCode(DiscoveredDevice d) async {
    const salt = 'cocoon-device-link-v1';
    final code = widget.svc.pairCodeWith(d.id, salt) ?? '（Rust 核心不可用）';
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '与「${d.name}」配对',
        message: '让对方也打开「添加设备」看到你的手机，比对确认码：\n\n'
            '$code\n\n一致即确认是同一局域网的对方设备。',
        confirmText: '确认配对',
        onConfirm: () => Navigator.of(context).pop(true),
        onCancel: () => Navigator.of(context).pop(false),
      ),
    );
    if (confirmed == true) {
      await widget.svc.addPaired(d);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已与「${d.name}」配对')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final devices = widget.svc.devices;
    return Container(
      height: MediaQuery.of(context).size.height * 0.72,
      decoration: BoxDecoration(
        color: AColors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
      child: Column(children: [
        Container(width: 36, height: 4,
            decoration: BoxDecoration(color: AColors.lineSoft,
                borderRadius: BorderRadius.circular(99))),
        const SizedBox(height: 14),
        Row(children: [
          Text('添加设备', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AColors.ink)),
          const Spacer(),
          SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AColors.accent)),
          const SizedBox(width: 6),
          Text('扫描中', style: TextStyle(fontSize: 12, color: AColors.muted)),
        ]),
        const SizedBox(height: 6),
        Text('正在寻找同一 WiFi 下的手机…', style: TextStyle(fontSize: 11, color: AColors.faint)),
        const SizedBox(height: 12),
        Expanded(
          child: devices.isEmpty
              ? QEmpty(icon: Icons.radar_outlined, text: '还没发现设备\n确认两台手机连同一个 WiFi')
              : ListView.builder(
                  itemCount: devices.length,
                  itemBuilder: (_, i) {
                    final d = devices[i];
                    final paired = widget.svc.isPaired(d.id);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: QCard(
                        padding: const EdgeInsets.all(14),
                        child: Row(children: [
                          Container(width: 40, height: 40,
                              decoration: BoxDecoration(color: AColors.violet.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(12)),
                              child: Icon(Icons.phone_android_outlined, size: 20, color: AColors.violet)),
                          const SizedBox(width: 12),
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(d.name, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AColors.ink)),
                            const SizedBox(height: 3),
                            Text(d.ip, style: TextStyle(fontSize: 11, color: AColors.muted)),
                          ])),
                          QButton(
                            label: paired ? '已配对' : '配对',
                            style: paired ? QButtonStyle.outline : QButtonStyle.tonal,
                            onTap: paired ? null : () => _showPairCode(d),
                          ),
                        ]),
                      ),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}