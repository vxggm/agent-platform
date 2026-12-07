// AI 渠道配置页。填 baseUrl / apiKey / model，选协议，测试连通，拉模型列表。
//
// 【为什么必须有这一页】
//   主人在 11-10 明确要求「绝不硬编码 API Key」，
//   key 一律由用户自己填、存本地。这一页就是那个入口。
//
// 【6.0.1 改进（真机反馈）】
//   1. 加「跳过」——主人可以先去逛界面，回头再配。
//   2. 加「获取模型列表」——不再手打模型名。
//   3. 错误不再只说「网络连接失败」——把原始异常 + 目标 URL 一起显示。
//   4. 加「官方模型」预设——点一下就把 Base URL 填成自建网关。
//   5. 保存后由父层落盘到 ConfigStore，冷启动不用重配。
import 'package:flutter/material.dart';

import '../../ai/ai_client.dart';
import '../../ai/model_list_service.dart';
import '../../ai/models.dart';
import '../../data/config_store.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class AiConfigPage extends StatefulWidget {
  const AiConfigPage({
    super.key,
    this.onBack,
    this.onSkip,
    this.initialKind = ProviderKind.openaiChat,
    this.initialBaseUrl = '',
    this.initialApiKey = '',
    this.initialModel = '',
    /// 正在编辑的方案名。
    ///
    /// 【为什么必须有】
    ///   之前 _save() 只写 ConfigStore.save()（v1 单配置），
    ///   从不写 v2 多方案存储 → 无论配多少次都只有「默认」一条。
    ///   带上名字后保存走 upsertProfile，同名覆盖 / 新名新增。
    this.profileName,
    this.onSaved,
  });

  final VoidCallback? onBack;

  /// 「跳过」：不保存配置，直接进对话页。
  final VoidCallback? onSkip;

  final ProviderKind initialKind;
  final String initialBaseUrl;
  final String initialApiKey;
  final String initialModel;

  /// 正在编辑的方案名（null = 新建，保存时用输入的名字）。
  final String? profileName;

  /// 保存回调（父层负责持久化 + 重建 ChatController）。
  final void Function(ProviderConfig config)? onSaved;

  @override
  State<AiConfigPage> createState() => _AiConfigPageState();
}

class _AiConfigPageState extends State<AiConfigPage> {
  late ProviderKind _kind = widget.initialKind;
  late final _baseUrlCtrl = TextEditingController(
    text: widget.initialBaseUrl.isEmpty
        ? widget.initialKind.defaultBaseUrl
        : widget.initialBaseUrl,
  );
  late final _apiKeyCtrl = TextEditingController(text: widget.initialApiKey);
  late final _modelCtrl = TextEditingController(text: widget.initialModel);

  /// 方案名输入框（新建时可改，编辑时预填）。
  late final _profileNameCtrl = TextEditingController(
    text: widget.profileName ?? '',
  );

  bool _obscureKey = true;
  bool _testing = false;
  bool _loadingModels = false;
  String? _testResult;
  bool _testOk = false;

  /// 拉到的模型列表（弹出选择用）。
  List<String> _models = const [];

  /// 【照二代真源】本方案已配置的全部模型（provider.models）。
  ///   第一个 = 默认模型（写入 config.model）；可对每个模型设默认/删除。
  List<String> _configuredModels = <String>[];

  @override
  void initState() {
    super.initState();
    _loadExistingModels();
  }

  /// 进入编辑时把该方案已存的 models 读回来（照二代 getProviderProfile）。
  Future<void> _loadExistingModels() async {
    final name = widget.profileName;
    if (name == null || name.isEmpty) return;
    final all = await ConfigStore.loadProfiles();
    final p = all.where((x) => x.name == name).firstOrNull;
    if (p == null || !mounted) return;
    final list = p.effectiveModels;
    setState(() {
      _configuredModels = List<String>.from(list);
      if (_modelCtrl.text.trim().isEmpty && list.isNotEmpty) {
        _modelCtrl.text = list.first;
      }
    });
  }

  @override
  void dispose() {
    _baseUrlCtrl.dispose();
    _apiKeyCtrl.dispose();
    _modelCtrl.dispose();
    super.dispose();
  }

  ProviderConfig _buildConfig({int? maxTokens}) => ProviderConfig(
        kind: _kind,
        baseUrl: _baseUrlCtrl.text.trim(),
        apiKey: _apiKeyCtrl.text.trim(),
        model: _modelCtrl.text.trim(),
        maxTokens: maxTokens,
      );

  bool get _canTest =>
      _baseUrlCtrl.text.trim().isNotEmpty &&
      _apiKeyCtrl.text.trim().isNotEmpty;

  bool get _canSave => _canTest && _modelCtrl.text.trim().isNotEmpty;

  /// 测试连通。
  Future<void> _test() async {
    if (!_canTest || _testing) return;
    setState(() {
      _testing = true;
      _testResult = null;
    });

    final client = AiClient();
    final sw = Stopwatch()..start();
    try {
      final cfg = _buildConfig(maxTokens: 8);
      final stream = client.stream(
        [
          UIMessage(
            role: MessageRole.user,
            parts: const [TextPart('hi')],
          ),
        ],
        cfg,
      );

      var got = 0;
      await for (final chunk in stream) {
        if (chunk is TextDelta || chunk is TextStart || chunk is Finish) {
          got++;
          if (got >= 2) break;
        }
      }
      sw.stop();

      if (!mounted) return;
      if (got == 0) {
        setState(() {
          _testOk = false;
          _testResult = '连接成功但没有收到内容，请检查模型名是否正确';
        });
      } else {
        setState(() {
          _testOk = true;
          _testResult = '连接成功（${sw.elapsedMilliseconds} ms）';
        });
      }
    } catch (e) {
      sw.stop();
      if (!mounted) return;
      setState(() {
        _testOk = false;
        _testResult = _describeError(e, _baseUrlCtrl.text.trim());
      });
    } finally {
      client.close();
      if (mounted) setState(() => _testing = false);
    }
  }

  /// 拉模型列表。
  Future<void> _loadModels() async {
    if (!_canTest || _loadingModels) return;
    setState(() {
      _loadingModels = true;
      _testResult = null;
    });

    final svc = ModelListService();
    try {
      final list = await svc.fetch(_buildConfig());
      if (!mounted) return;
      setState(() {
        _models = list;
        _testOk = true;
        _testResult = '拉到 ${list.length} 个模型，点「模型名」右侧按钮或下方链接选择';
      });
      _showModelPicker();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testOk = false;
        _testResult = e is ModelListException
            ? e.message
            : _describeError(e, _baseUrlCtrl.text.trim());
      });
    } finally {
      svc.close();
      if (mounted) setState(() => _loadingModels = false);
    }
  }

  /// 【照二代真源 _AvailableModelDialog】一次可多选多个模型，
  ///   选中的全部加入本方案的 _configuredModels；第一个同时设为默认。
  void _showModelPicker() {
    if (_models.isEmpty) return;
    final selected = <String>{};
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheet) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                  child: Row(
                    children: [
                      Text('选择模型（可多选）',
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: AColors.ink)),
                      const Spacer(),
                      TextButton(
                        onPressed: () {
                          if (selected.isEmpty) return;
                          setState(() {
                            for (final m in selected) {
                              if (!_configuredModels.contains(m)) {
                                _configuredModels.add(m);
                              }
                            }
                            if (_modelCtrl.text.trim().isEmpty &&
                                _configuredModels.isNotEmpty) {
                              _modelCtrl.text = _configuredModels.first;
                            }
                          });
                          Navigator.of(ctx).pop();
                        },
                        child: Text('添加 ${selected.length} 个',
                            style: TextStyle(color: AColors.accent)),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        icon: const Icon(Icons.close, size: 18),
                        color: AColors.muted,
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _models.length,
                    itemBuilder: (c, i) {
                      final name = _models[i];
                      final checked = selected.contains(name) ||
                          _configuredModels.contains(name);
                      return CheckboxListTile(
                        dense: true,
                        value: checked,
                        title: Text(name,
                            style: TextStyle(
                                fontSize: 13,
                                color: AColors.ink,
                                fontWeight: checked
                                    ? FontWeight.w600
                                    : FontWeight.w400)),
                        activeColor: AColors.accent,
                        onChanged: _configuredModels.contains(name)
                            ? null
                            : (v) => setSheet(() {
                                if (v == true) {
                                  selected.add(name);
                                } else {
                                  selected.remove(name);
                                }
                              }),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 设某个模型为默认（改 _modelCtrl）。
  void _setDefaultModel(String name) => setState(() => _modelCtrl.text = name);

  /// 从本方案移除一个模型。
  void _removeModel(String name) => setState(() {
    _configuredModels.remove(name);
    if (_modelCtrl.text.trim() == name) {
      _modelCtrl.text = _configuredModels.isEmpty ? '' : _configuredModels.first;
    }
  });

  Future<void> _save() async {
    if (!_canSave) return;

    // 方案名：编辑时预填可改；新建时必须起名（空则给默认名）
    final name = _profileNameCtrl.text.trim().isNotEmpty
        ? _profileNameCtrl.text.trim()
        : (widget.profileName ??
            '方案 ${DateTime.now().month}-${DateTime.now().day}');

    final cfg = _buildConfig();

    // 【照二代真源】一个方案挂多个模型：_configuredModels 是用户在本方案
    //   里选中的全部模型（多选列表），_modelCtrl 是默认模型。
    //   确保默认模型一定在列表里（用户手填了一个新模型名时）。
    final merged = <String>{..._configuredModels};
    if (cfg.model.isNotEmpty) merged.add(cfg.model);
    merged.removeWhere((s) => s.isEmpty);
    final modelList = merged.toList();

    // 【多方案写入】upsertProfile 按 name 匹配：同名覆盖 / 新名新增。
    //   再 setActiveProfile 让它立即生效 —— 与一代
    //   ApiConfigActivity「保存即切换」的语义一致。
    //   ConfigStore.save(v1) 也同步写一份：冷启动兼容读旧键。
    await ConfigStore.upsertProfile(
      ProviderProfile(name: name, config: cfg, models: modelList),
    );
    await ConfigStore.setActiveProfile(name);
    await ConfigStore.save(cfg);
    await ConfigStore.setSkipped(false);
    if (!mounted) return;
    widget.onSaved?.call(cfg);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已保存方案「$name」'),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  Future<void> _skip() async {
    await ConfigStore.setSkipped(true);
    if (!mounted) return;
    widget.onSkip?.call();
  }

  /// 把异常拆成「结论 + 原始信息」两段，方便排查。
  String _describeError(Object e, String baseUrl) {
    if (e is AiHttpException) {
      final u = e.url ?? baseUrl;
      return '${e.readableMessage}\n目标: $u';
    }
    if (e is AiProtocolException) return e.message;

    final s = e.toString();
    if (s.contains('HandshakeException')) {
      return 'TLS 握手失败（代理证书 / 系统时间 / SNI 拦截）\n目标: $baseUrl\n原始: $s';
    }
    if (s.contains('SocketException')) {
      return 'TCP 连接失败（域名不通 / 端口被封 / 无网络）\n目标: $baseUrl\n原始: $s';
    }
    if (s.contains('TimeoutException')) {
      return '请求超时\n目标: $baseUrl\n原始: $s';
    }
    return s;
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: 'AI 渠道',
      subtitle: 'API Key 只存在本机，不会上传',
      onBack: widget.onBack,
      actions: [
        if (widget.onSkip != null)
          TextButton(
            onPressed: _skip,
            child: Text(
              '跳过',
              style: TextStyle(fontSize: 13, color: AColors.muted),
            ),
          ),
      ],
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          QSpace.page,
          0,
          QSpace.page,
          QSpace.xxl,
        ),
        children: [
          // ---------------- 方案名 ----------------
          //
          // 【为什么放最顶上】
          //   用户第一个要想清楚的就是「这套配置叫什么」——
          //   比如填完 key 才想起来没起名，回滚到这里很别扭。
          QStaggeredIn(
            index: 0,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const QSectionTitle('方案'),
                QCard(
                  child: TextField(
                    controller: _profileNameCtrl,
                    maxLength: 20,
                    style: TextStyle(fontSize: 14, color: AColors.ink),
                    decoration: InputDecoration(
                      hintText: '给这套配置起个名字（如：中转站A / 官方直连）',
                      counterStyle:
                          TextStyle(fontSize: 10, color: AColors.faint),
                      border: InputBorder.none,
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
          ),

          // ---------------- 协议 ----------------
          const QSectionTitle('协议'),
          QStaggeredIn(
            index: 1,
            child: QCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  for (final k in ProviderKind.values) ...[
                    _kindRow(k),
                    if (k != ProviderKind.values.last) _divider(),
                  ],
                ],
              ),
            ),
          ),

          // ---------------- 连接 ----------------
          const QSectionTitle('连接'),
          QStaggeredIn(
            index: 2,
            child: QCard(
              child: Column(
                children: [
                  _field(
                    label: 'Base URL',
                    controller: _baseUrlCtrl,
                    hint: 'https://api.openai.com/v1',
                  ),
                  const SizedBox(height: QSpace.lg),
                  _field(
                    label: 'API Key',
                    controller: _apiKeyCtrl,
                    hint: 'sk-...',
                    obscure: _obscureKey,
                    trailing: IconButton(
                      onPressed: () =>
                          setState(() => _obscureKey = !_obscureKey),
                      icon: Icon(
                        _obscureKey
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 18,
                      ),
                      color: AColors.muted,
                    ),
                  ),
                  const SizedBox(height: QSpace.lg),
                  _field(
                    label: '模型名',
                    controller: _modelCtrl,
                    hint: 'gpt-4o-mini / claude-3-5-sonnet / gemini-2.0-flash',
                    trailing: IconButton(
                      onPressed:
                          _canTest && !_loadingModels ? _loadModels : null,
                      tooltip: '获取模型列表',
                      icon: _loadingModels
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.download_outlined, size: 18),
                      color: AColors.accent,
                    ),
                  ),
                  if (_models.isNotEmpty) ...[
                    const SizedBox(height: QSpace.sm),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: _showModelPicker,
                        child: Text(
                          '从已拉取的 ${_models.length} 个模型里选',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AColors.accent,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),

          // ---------------- 本方案已配置的模型（照二代 provider.models）----------------
          const QSectionTitle('本方案的模型'),
          QStaggeredIn(
            index: 3,
            child: QCard(
              padding: EdgeInsets.zero,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_configuredModels.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(QSpace.md),
                      child: Text(
                        '还没有配置模型。填「模型名」保存，或点上方获取模型列表多选。',
                        style: TextStyle(fontSize: 12, color: AColors.muted),
                      ),
                    )
                  else
                    for (final m in _configuredModels)
                      _modelRow(m),
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: QSpace.md, vertical: 4),
                    child: TextButton.icon(
                      onPressed: _canTest && !_loadingModels ? _loadModels : null,
                      icon: Icon(Icons.add, size: 16, color: AColors.accent),
                      label: Text('获取模型列表并添加',
                          style: TextStyle(fontSize: 12.5, color: AColors.accent)),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // ---------------- 测试结果 ----------------
          if (_testResult != null) ...[
            const SizedBox(height: QSpace.lg),
            Container(
              padding: const EdgeInsets.all(QSpace.md),
              decoration: BoxDecoration(
                color: _testOk ? AColors.successSoft : AColors.dangerSoft,
                borderRadius: BorderRadius.circular(QRadius.button),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    _testOk
                        ? Icons.check_circle_outline
                        : Icons.error_outline,
                    size: 16,
                    color: _testOk ? AColors.success : AColors.danger,
                  ),
                  const SizedBox(width: QSpace.sm),
                  Expanded(
                    child: SelectableText(
                      _testResult!,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.45,
                        color: _testOk ? AColors.success : AColors.danger,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: QSpace.xl),
          Row(
            children: [
              Expanded(
                child: QButton(
                  label: _testing ? '测试中…' : '测试连接',
                  style: QButtonStyle.outline,
                  expand: true,
                  loading: _testing,
                  onTap: _canTest ? _test : null,
                ),
              ),
              const SizedBox(width: QSpace.md),
              Expanded(
                child: QButton(
                  label: '保存',
                  expand: true,
                  icon: Icons.check,
                  onTap: _canSave ? _save : null,
                ),
              ),
            ],
          ),
          const SizedBox(height: QSpace.md),
          Center(
            child: TextButton(
              onPressed: _skip,
              child: Text(
                '先跳过，稍后再配',
                style: TextStyle(fontSize: 12, color: AColors.muted),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 单个已配置模型行（照二代 _ProviderDetailScreen 模型列表）。
  Widget _modelRow(String name) {
    final isDefault = _modelCtrl.text.trim() == name;
    return InkWell(
      onTap: () => _setDefaultModel(name),
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: QSpace.md, vertical: 10),
        child: Row(
          children: [
            Icon(
              isDefault
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 16,
              color: isDefault ? AColors.accent : AColors.faint,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: isDefault ? FontWeight.w600 : FontWeight.w400,
                  color: isDefault ? AColors.accent : AColors.ink,
                ),
              ),
            ),
            if (isDefault)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: AColors.accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text('默认',
                    style: TextStyle(fontSize: 10, color: AColors.accent)),
              ),
            IconButton(
              icon: const Icon(Icons.close, size: 15),
              color: AColors.faint,
              tooltip: '移除模型',
              onPressed: () => _removeModel(name),
            ),
          ],
        ),
      ),
    );
  }

  Widget _divider() => Padding(
        padding: const EdgeInsets.only(left: QSpace.md),
        child: Container(height: 1, color: AColors.lineSoft),
      );

  Widget _kindRow(ProviderKind k) {
    final selected = _kind == k;
    return InkWell(
      onTap: () {
        setState(() {
          _kind = k;
          // 切协议时，如果 baseUrl 还是上一个的默认值，就自动换成新的
          final oldDefaults = [
            ...ProviderKind.values.map((e) => e.defaultBaseUrl),
          ];
          if (oldDefaults.contains(_baseUrlCtrl.text.trim())) {
            _baseUrlCtrl.text = k.defaultBaseUrl;
          }
          _testResult = null;
          _models = const [];
        });
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: QSpace.md,
          vertical: QSpace.md,
        ),
        child: Row(
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 18,
              color: selected ? AColors.accent : AColors.faint,
            ),
            const SizedBox(width: QSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    k.label,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight:
                          selected ? FontWeight.w600 : FontWeight.w400,
                      color: AColors.ink,
                    ),
                  ),
                  Text(
                    k.defaultBaseUrl,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.5, color: AColors.muted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _field({
    required String label,
    required TextEditingController controller,
    String? hint,
    bool obscure = false,
    Widget? trailing,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
            color: AColors.muted,
          ),
        ),
        const SizedBox(height: QSpace.xs),
        Container(
          decoration: BoxDecoration(
            color: AColors.surfaceAlt,
            borderRadius: BorderRadius.circular(QRadius.input),
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  obscureText: obscure,
                  style: TextStyle(fontSize: 13.5, color: AColors.ink),
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    hintText: hint,
                    hintStyle: TextStyle(
                      fontSize: 13,
                      color: AColors.faint,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: QSpace.md,
                      vertical: 13,
                    ),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              if (trailing != null) trailing,
            ],
          ),
        ),
      ],
    );
  }
}