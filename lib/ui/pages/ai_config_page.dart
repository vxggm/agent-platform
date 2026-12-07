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
    /// 进入编辑时本方案已配置的全部模型（二代 provider.models）。
    ///
    /// 【为什么走构造参数而不是只靠 _loadExistingModels 读盘】
    ///   从「方案管理」点编辑进来时，UI 上正在编辑的可能是刚改名、
    ///   或还没落盘的新名字；靠名字回读磁盘会读到错的条目。
    ///   显式传进来最稳。
    this.initialModels = const <ModelProfile>[],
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

  /// 该方案已配置的模型列表（编辑时带进来，保存原样回写）。
  final List<ModelProfile> initialModels;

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

  /// 【照真源】本方案已配置的全部模型（provider.models）。
  ///   第一个 = 默认模型（写入 config.model）；可对每个模型设默认/删除。
  List<ModelProfile> _configuredModels = <ModelProfile>[];

  @override
  void initState() {
    super.initState();
    _configuredModels = List<ModelProfile>.from(widget.initialModels);
    _loadExistingModels();
  }

  /// 进入编辑时把该方案已存的 models 读回来（照二代 getProviderProfile）。
  ///
  /// 【为什么只在「编辑已有方案」时读】
  ///   新建方案（profileName == null）如果也去读，会撞到 UI 上预填的
  ///   「新方案 N」同名条目，或者干脆读到空 —— 两种都错。
  Future<void> _loadExistingModels() async {
    final name = widget.profileName;
    if (name == null || name.isEmpty) return;
    final all = await ConfigStore.loadProfiles();
    final p = all.where((x) => x.name == name).firstOrNull;
    if (p == null || !mounted) return;
    final list = p.effectiveModels;
    setState(() {
      // 调用方已经显式传了 initialModels 时，以调用方为准（避免覆盖）
      if (_configuredModels.isEmpty) {
        _configuredModels = List<ModelProfile>.from(list);
      }
      if (_modelCtrl.text.trim().isEmpty && _configuredModels.isNotEmpty) {
        _modelCtrl.text = _configuredModels.first.id;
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
  ///
  /// 【为什么不用 CheckboxListTile 堆一堆】
  ///   二代真源是「搜索框 + 已选计数 + 全选当前列表 + 卡片行（勾选框 +
  ///   模型名 + 上下文胶囊）+ 底部 [取消][添加(N)]」，是一个正经的多选
  ///   对话框（ModelSettingsPanel.dart:2286-2619）。裸复选框列表既没有
  ///   搜索，也没法在几十个模型里操作，主人一眼看得出「不像」。
  void _showModelPicker() {
    if (_models.isEmpty) return;
    showDialog<bool>(
      context: context,
      builder: (ctx) => _AvailableModelDialog(
        models: _models,
        // 已在本方案里的模型：灰掉（真源也是排除已存在的）
        alreadyAdded: {for (final m in _configuredModels) m.id},
        onPicked: (picked) {
          setState(() {
            for (final m in picked) {
              if (!_configuredModels.any((e) => e.id == m.id)) {
                _configuredModels.add(m);
              }
            }
            if (_modelCtrl.text.trim().isEmpty &&
                _configuredModels.isNotEmpty) {
              _modelCtrl.text = _configuredModels.first.id;
            }
          });
        },
      ),
    ).then((wantManual) {
      // 对话框里点了「手动添加」→ 接着开手动输入框
      if (wantManual == true && mounted) _addManualModel();
    });
  }

  /// 手动输入模型 id（真源「手动添加」）。
  Future<void> _addManualModel() async {
    final ctrl = TextEditingController();
    final id = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(QRadius.sheet),
        ),
        title: Text('手动添加模型',
            style: TextStyle(fontSize: 15, color: AColors.ink)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: TextStyle(fontSize: 13.5, color: AColors.ink),
          decoration: const InputDecoration(hintText: '模型 ID，如 gpt-4o-mini'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text('取消', style: TextStyle(color: AColors.muted)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: Text('添加', style: TextStyle(color: AColors.accent)),
          ),
        ],
      ),
    );
    if (id == null || id.isEmpty) return;
    if (_configuredModels.any((e) => e.id == id)) return;
    setState(() {
      _configuredModels.add(ModelProfile(id: id));
      if (_modelCtrl.text.trim().isEmpty) _modelCtrl.text = id;
    });
    ctrl.dispose();
  }

  /// 设某个模型为默认（改 _modelCtrl）。
  void _setDefaultModel(String name) => setState(() => _modelCtrl.text = name);

  /// 从本方案移除一个模型。
  void _removeModel(String name) => setState(() {
        _configuredModels.removeWhere((e) => e.id == name);
        if (_modelCtrl.text.trim() == name) {
          _modelCtrl.text =
              _configuredModels.isEmpty ? '' : _configuredModels.first.id;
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
    //   顺序：默认模型排第一（真源 provider.models 的约定）。
    final merged = <String, ModelProfile>{
      for (final m in _configuredModels) m.id: m,
    };
    if (cfg.model.isNotEmpty) {
      merged.putIfAbsent(cfg.model, () => ModelProfile(id: cfg.model));
    }
    final modelList = <ModelProfile>[
      if (merged.containsKey(cfg.model)) merged[cfg.model]!,
      for (final e in merged.entries)
        if (e.key != cfg.model) e.value,
    ];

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
                        '还没有配置模型。点下面「获取模型列表」一次多选，或手动添加。',
                        style: TextStyle(fontSize: 12, color: AColors.muted),
                      ),
                    )
                  else
                    for (final m in _configuredModels) _modelRow(m),
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: QSpace.md, vertical: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextButton.icon(
                            onPressed:
                                _canTest && !_loadingModels ? _loadModels : null,
                            icon: Icon(Icons.playlist_add,
                                size: 16, color: AColors.accent),
                            label: Text('获取模型列表',
                                style: TextStyle(
                                    fontSize: 12.5, color: AColors.accent)),
                          ),
                        ),
                        Container(width: 1, height: 18, color: AColors.lineSoft),
                        Expanded(
                          child: TextButton.icon(
                            onPressed: _addManualModel,
                            icon: Icon(Icons.edit_outlined,
                                size: 16, color: AColors.inkSoft),
                            label: Text('手动添加',
                                style: TextStyle(
                                    fontSize: 12.5, color: AColors.inkSoft)),
                          ),
                        ),
                      ],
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

  /// 单个已配置模型行（照二代 _ModelNameRow + _ProviderDetailScreen 模型列表）。
  ///   显示 listedName（没有就 id）+ 上下文胶囊 + 默认标记 + 移除。
  Widget _modelRow(ModelProfile m) {
    final isDefault = _modelCtrl.text.trim() == m.id;
    final ctx = m.contextLabel;
    return InkWell(
      onTap: () => _setDefaultModel(m.id),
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    m.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: isDefault ? FontWeight.w600 : FontWeight.w400,
                      color: isDefault ? AColors.accent : AColors.ink,
                    ),
                  ),
                  // 展示名和 id 不一样时，副行显示真实 id（真源也这么区分）
                  if (m.displayName != m.id)
                    Text(
                      m.id,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: AColors.muted),
                    ),
                ],
              ),
            ),
            if (ctx != null) ...[
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                decoration: BoxDecoration(
                  color: AColors.accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(ctx,
                    style: TextStyle(fontSize: 10, color: AColors.accent)),
              ),
              const SizedBox(width: 6),
            ],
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
              onPressed: () => _removeModel(m.id),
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

// ============================================================
// 模型多选对话框 —— 1:1 照二代 _AvailableModelDialog
//   真源：ModelSettingsPanel.dart:2286-2619（对话框骨架）
//        :2622-2740（_AvailableModelItemCard 卡片行）
//
// 【为什么不复用 _showModelPicker 里裸 CheckboxListTile】
//   真源是正经对话框：搜索框 / 范围切换 / 全选当前列表 /
//   卡片行（勾选框 + 展示名 + 上下文胶囊）/ 底部计数 + [取消][添加(N)]。
//   裸复选框列表没搜索、没计数、没卡片，主人一眼就看出不像。
// ============================================================

/// 一次多选多个模型，返回选中的模型档案；取消返回 null。
class _AvailableModelDialog extends StatefulWidget {
  const _AvailableModelDialog({
    required this.models,
    required this.alreadyAdded,
    required this.onPicked,
  });

  /// 接口拉到的全部模型 id。
  final List<String> models;

  /// 已经在本方案里的模型 id（灰掉不可再选）。
  final Set<String> alreadyAdded;

  /// 用户点「添加」后的回调。
  final ValueChanged<List<ModelProfile>> onPicked;

  @override
  State<_AvailableModelDialog> createState() => _AvailableModelDialogState();
}

class _AvailableModelDialogState extends State<_AvailableModelDialog> {
  final _searchCtrl = TextEditingController();

  /// 本次勾选的模型 id（真源 _selectedModelIds）。
  final Set<String> _selected = <String>{};

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  /// 按搜索词过滤后的可见模型（真源 _filteredModels:2208-2224）。
  List<String> get _filtered {
    final q = _searchCtrl.text.trim().toLowerCase();
    if (q.isEmpty) return widget.models;
    return widget.models
        .where((m) => m.toLowerCase().contains(q))
        .toList(growable: false);
  }

  /// 当前过滤结果是否全选（真源 _areAllFilteredSelected:2261-2268）。
  bool get _allFilteredSelected {
    final list = _filtered;
    if (list.isEmpty) return false;
    return list.every(_selected.contains);
  }

  /// 全选 / 取消全选当前列表（真源 _toggleSelectAll:2271-2283）。
  void _toggleSelectAll() {
    final list = _filtered;
    setState(() {
      if (_allFilteredSelected) {
        for (final m in list) {
          _selected.remove(m);
        }
      } else {
        for (final m in list) {
          if (!widget.alreadyAdded.contains(m)) _selected.add(m);
        }
      }
    });
  }

  void _toggle(String id) {
    if (widget.alreadyAdded.contains(id)) return;
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  /// 按模型列表原顺序返回选中项（真源 _selectedModels:2254-2258）。
  List<ModelProfile> get _pickedModels => [
        for (final m in widget.models)
          if (_selected.contains(m)) ModelProfile(id: m),
      ];

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final dialogWidth = (size.width - 32).clamp(320.0, 560.0).toDouble();
    final dialogHeight = (size.height - 48).clamp(320.0, 600.0).toDouble();
    final filtered = _filtered;

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      clipBehavior: Clip.antiAlias,
      backgroundColor: AColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(QRadius.sheet),
      ),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          children: [
            // ---- 标题行：图标 + 标题 + [手动添加] + [关闭] ----
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 12, 12),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: AColors.accent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Center(
                      child: Icon(Icons.layers_outlined,
                          size: 18, color: AColors.accent),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '添加模型',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AColors.ink,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      // 返回 true = 外层接着开手动输入框
                      Navigator.of(context).pop(true);
                    },
                    child: Text('手动添加',
                        style:
                            TextStyle(fontSize: 12.5, color: AColors.accent)),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close, size: 16, color: AColors.muted),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Container(height: 1, color: AColors.lineSoft),

            // ---- 搜索框 + 全选 ----
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Column(
                children: [
                  Container(
                    height: 38,
                    decoration: BoxDecoration(
                      color: AColors.surfaceAlt,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: AColors.lineSoft.withValues(alpha: 0.6),
                      ),
                    ),
                    child: TextField(
                      controller: _searchCtrl,
                      style: TextStyle(fontSize: 13, color: AColors.ink),
                      textAlignVertical: TextAlignVertical.center,
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding:
                            const EdgeInsets.symmetric(horizontal: 12),
                        border: InputBorder.none,
                        prefixIcon: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Icon(Icons.search,
                              size: 16, color: AColors.muted),
                        ),
                        prefixIconConstraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                        hintText: '搜索模型',
                        hintStyle:
                            TextStyle(fontSize: 13, color: AColors.faint),
                        suffixIcon: _searchCtrl.text.isNotEmpty
                            ? IconButton(
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                icon: Icon(Icons.close,
                                    size: 14, color: AColors.muted),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() {});
                                },
                              )
                            : null,
                        suffixIconConstraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Text(
                        '共 ${widget.models.length} 个',
                        style: TextStyle(fontSize: 11.5, color: AColors.muted),
                      ),
                      const Spacer(),
                      if (filtered.isNotEmpty)
                        GestureDetector(
                          onTap: _toggleSelectAll,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 7),
                            decoration: BoxDecoration(
                              color: AColors.surfaceAlt,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color:
                                    AColors.lineSoft.withValues(alpha: 0.5),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  _allFilteredSelected
                                      ? Icons.close
                                      : Icons.check_box_outlined,
                                  size: 14,
                                  color: _allFilteredSelected
                                      ? AColors.danger
                                      : AColors.accent,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  _allFilteredSelected ? '清空' : '全选当前',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: _allFilteredSelected
                                        ? AColors.danger
                                        : AColors.accent,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),

            // ---- 模型卡片列表 ----
            Expanded(
              child: filtered.isEmpty
                  ? ListView(
                      padding: const EdgeInsets.symmetric(
                          vertical: 36, horizontal: 16),
                      children: [
                        Center(
                          child: Icon(Icons.search_off,
                              size: 36,
                              color: AColors.muted.withValues(alpha: 0.5)),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '没有匹配的模型',
                          textAlign: TextAlign.center,
                          style:
                              TextStyle(fontSize: 12.5, color: AColors.muted),
                        ),
                      ],
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                      itemCount: filtered.length,
                      itemBuilder: (_, i) {
                        final id = filtered[i];
                        return _AvailableModelItemCard(
                          modelId: id,
                          selected: _selected.contains(id),
                          alreadyAdded: widget.alreadyAdded.contains(id),
                          onTap: () => _toggle(id),
                        );
                      },
                    ),
            ),

            Container(height: 1, color: AColors.lineSoft),

            // ---- 底部：计数 + [取消][添加(N)] ----
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _selected.isEmpty ? '' : '已选 ${_selected.length} 个',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: AColors.muted,
                      ),
                    ),
                  ),
                  QButton(
                    label: '取消',
                    style: QButtonStyle.outline,
                    pill: true,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 10),
                  QButton(
                    label: '添加 (${_selected.length})',
                    pill: true,
                    onTap: _selected.isEmpty
                        ? null
                        : () {
                            widget.onPicked(_pickedModels);
                            Navigator.of(context).pop();
                          },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 模型卡片行（真源 _AvailableModelItemCard:2622-2740）。
/// 勾选框 + 展示名 + 上下文胶囊；已加入的灰掉并显示「已添加」。
class _AvailableModelItemCard extends StatelessWidget {
  const _AvailableModelItemCard({
    required this.modelId,
    required this.selected,
    required this.alreadyAdded,
    required this.onTap,
  });

  final String modelId;
  final bool selected;
  final bool alreadyAdded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final highlight = selected;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: alreadyAdded
            ? AColors.surfaceAlt.withValues(alpha: 0.5)
            : highlight
                ? AColors.accent.withValues(alpha: 0.14)
                : AColors.surfaceAlt.withValues(alpha: 0.45),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: highlight
                ? AColors.accent.withValues(alpha: 0.45)
                : AColors.lineSoft.withValues(alpha: 0.35),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: alreadyAdded ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Row(
              children: [
                // 勾选框（真源 _ModernCheckbox）
                Container(
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(
                    color: alreadyAdded
                        ? AColors.faint.withValues(alpha: 0.25)
                        : selected
                            ? AColors.accent
                            : Colors.transparent,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(
                      color: alreadyAdded
                          ? AColors.faint
                          : selected
                              ? AColors.accent
                              : AColors.muted.withValues(alpha: 0.6),
                      width: 1.5,
                    ),
                  ),
                  child: selected
                      ? const Icon(Icons.check, size: 12, color: Colors.white)
                      : null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    modelId,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight:
                          selected ? FontWeight.w600 : FontWeight.w400,
                      color: alreadyAdded
                          ? AColors.faint
                          : selected
                              ? AColors.accent
                              : AColors.ink,
                    ),
                  ),
                ),
                if (alreadyAdded) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: AColors.faint.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text('已添加',
                        style:
                            TextStyle(fontSize: 10, color: AColors.muted)),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}