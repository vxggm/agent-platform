// 设备互联页 —— 照抄二代 DeviceSpaceDiscoveryPanel 的手机交互（只抄 UI，不抄 core）。
//
// 【二代的设计原则（DeviceSpaceDiscoveryPanel.dart:23 原文）】
//   "One primary action; technical controls and history live in secondary dialogs."
//   → 主界面只有「添加设备」一个主按钮 + 「更多」二级菜单；
//     发现/配对全在弹窗里自动进行；技术状态/IP 等塞进二级。
//
// 【我们不抄的】二代那套 Rust core（SPAKE2/QR/TCP-TLS Router）——本版没有，
//   局域网不加密，配对码用 Rust 核心里的简易确认码；底层换成 UDP 定向广播发现。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../service/device_link_ffi.dart';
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

  @override
  void initState() {
    super.initState();
    _svc.init(); // 读/生成本机 ID 和名字（不必等，弹窗打开时已就绪）
  }

  /// 主操作：打开「添加设备」发现弹窗（照二代 _addDevice）。
  Future<void> _addDevice() async {
    await _svc.init();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _AddDeviceSheet(svc: _svc),
    );
  }

  /// 二级菜单（照二代 _secondary：More → 连接设置/技术信息）。
  void _more() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 36, height: 4,
              decoration: BoxDecoration(
                color: AColors.lineSoft,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            const SizedBox(height: 8),
            ListTile(
              leading: Icon(Icons.tune_rounded, color: AColors.accent),
              title: Text('设备名称', style: TextStyle(color: AColors.ink)),
              subtitle: Text(_svc.deviceName.isEmpty ? '未设置' : _svc.deviceName,
                  style: TextStyle(color: AColors.muted, fontSize: 11)),
              onTap: () {
                Navigator.pop(context);
                _rename();
              },
            ),
            ListTile(
              leading: Icon(Icons.info_outline, color: AColors.muted),
              title: Text('技术信息', style: TextStyle(color: AColors.ink)),
              subtitle: Text('发现状态 / Rust 核心 / 端口',
                  style: TextStyle(color: AColors.muted, fontSize: 11)),
              onTap: () {
                Navigator.pop(context);
                _techInfo();
              },
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  Future<void> _rename() async {
    final ctrl = TextEditingController(text: _svc.deviceName);
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '设备名称',
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: '对方会看到这个名字'),
        ),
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
            'Rust 核心: ${_svc.rustReady ? "已加载" : "未加载（发现不可用）"}\n'
            '发现端口: UDP $kLinkPort\n'
            '范围: 同一 WiFi 局域网',
        confirmText: '知道了',
        onConfirm: () => Navigator.of(context).pop(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '设备互联',
      subtitle: '发现并连接附近的手机',
      onBack: widget.onBack,
      actions: [
        QIconButton(
          icon: Icons.more_horiz_rounded,
          tooltip: '更多',
          background: Colors.transparent,
          onTap: _more,
        ),
      ],
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
        child: Column(
          children: [
            QStaggeredIn(
              index: 0,
              child: QCard(
                padding: const EdgeInsets.all(20),
                child: Column(
                  children: [
                    Container(
                      width: 56, height: 56,
                      decoration: BoxDecoration(
                        color: AColors.accent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Icon(Icons.devices_other_rounded,
                          size: 28, color: AColors.accent),
                    ),
                    const SizedBox(height: 14),
                    Text('连接另一台手机',
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: AColors.ink)),
                    const SizedBox(height: 6),
                    Text('两台手机连同一个 WiFi，即可发现并配对',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 12, height: 1.5, color: AColors.muted)),
                    const SizedBox(height: 18),
                    QButton(
                      label: '添加设备',
                      pill: true,
                      expand: true,
                      onTap: _addDevice,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),
            QStaggeredIn(
              index: 1,
              child: QCard(
                color: AColors.surfaceAlt,
                border: false,
                shadow: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('说明',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AColors.ink)),
                    for (final line in const [
                      '· 设备之间点对点直连，不经过云端服务器',
                      '· 无需登录，两台设备各自独立',
                      '· 点击「添加设备」后自动扫描附近设备',
                      '· 配对时比对 6 位确认码，一致即可',
                    ])
                      Padding(
                        padding: const EdgeInsets.only(top: 7),
                        child: Text(line,
                            style: TextStyle(
                                fontSize: 12, height: 1.5, color: AColors.muted)),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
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
    widget.svc.start(); // 打开弹窗即自动开始发现（照二代 autoScan）
    _tick = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    widget.svc.removeListener(_onChanged);
    widget.svc.stop(); // 关弹窗即停止发现（二代关 dialog 也会 cancel 扫描）
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _showPairCode(DiscoveredDevice d) async {
    const salt = 'cocoon-device-link-v1';
    final code = widget.svc.pairCodeWith(d.id, salt) ?? '（Rust 核心不可用）';
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (_) => QDialog(
        title: '与「${d.name}」配对',
        message: '让对方也打开「添加设备」看到你的手机，比对确认码：\n\n'
            '$code\n\n一致即确认是同一局域网的对方设备。',
        confirmText: '知道了',
        onConfirm: () => Navigator.of(context).pop(),
      ),
    );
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
      child: Column(
        children: [
          Container(width: 36, height: 4,
              decoration: BoxDecoration(
                  color: AColors.lineSoft,
                  borderRadius: BorderRadius.circular(99))),
          const SizedBox(height: 14),
          Row(
            children: [
              Text('添加设备',
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: AColors.ink)),
              const Spacer(),
              SizedBox(
                width: 16, height: 16,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: AColors.accent)),
              const SizedBox(width: 6),
              Text('扫描中', style: TextStyle(fontSize: 12, color: AColors.muted)),
            ],
          ),
          const SizedBox(height: 6),
          Text('正在寻找同一 WiFi 下的手机…',
              style: TextStyle(fontSize: 11, color: AColors.faint)),
          const SizedBox(height: 12),
          Expanded(
            child: devices.isEmpty
                ? QEmpty(
                    icon: Icons.radar_outlined,
                    text: '还没发现设备\n确认两台手机连同一个 WiFi',
                  )
                : ListView.builder(
                    itemCount: devices.length,
                    itemBuilder: (_, i) => Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: QCard(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          children: [
                            Container(
                              width: 40, height: 40,
                              decoration: BoxDecoration(
                                color: AColors.violet.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Icon(Icons.phone_android_outlined,
                                  size: 20, color: AColors.violet),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(devices[i].name,
                                      style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: AColors.ink)),
                                  const SizedBox(height: 3),
                                  Text(devices[i].ip,
                                      style: TextStyle(
                                          fontSize: 11, color: AColors.muted)),
                                ],
                              ),
                            ),
                            QButton(
                              label: '配对',
                              style: QButtonStyle.tonal,
                              onTap: () => _showPairCode(devices[i]),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}