// AI 渠道配置页。填 baseUrl / apiKey / model，选协议，测试连通。
//
// 【为什么必须有这一页】
//   主人在 11-10 明确要求「绝不硬编码 API Key」，
//   key 一律由用户自己填、存本地。这一页就是那个入口。
//
// 【协议选择】
//   四个选项对应 ai_client.dart 的 ProviderKind：
//     OpenAI 兼容 / Claude / Gemini / Grok
//   选中后自动填对应默认 baseUrl（用户可改）。
//
// 【连通测试】
//   发一条最短的 "hi" 流式请求，只关心是否收到第一个事件。
//   不消耗太多 token（maxTokens: 8）。
import 'package:flutter/material.dart';

import '../../ai/ai_client.dart';
import '../../ai/models.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class AiConfigPage extends StatefulWidget {
  const AiConfigPage({
    super.key,
    this.onBack,
    this.initialKind = ProviderKind.openaiChat,
    this.initialBaseUrl = '',
    this.initialApiKey = '',
    this.initialModel = '',
    this.onSaved,
  });

  final VoidCallback? onBack;
  final ProviderKind initialKind;
  final String initialBaseUrl;
  final String initialApiKey;
  final String initialModel;

  /// 保存回调（父层负责持久化）。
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

  bool _obscureKey = true;
  bool _testing = false;
  String? _testResult;
  bool _testOk = false;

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

  bool get _canSave =>
      _baseUrlCtrl.text.trim().isNotEmpty &&
      _apiKeyCtrl.text.trim().isNotEmpty &&
      _modelCtrl.text.trim().isNotEmpty;

  Future<void> _test() async {
    if (!_canSave || _testing) return;
    setState(() {
      _testing = true;
      _testResult = null;
    });

    final client = AiClient();
    final sw = Stopwatch()..start();
    try {
      // 发一条最短请求，只看能不能收到第一个事件
      final stream = client.stream(
        [
          UIMessage(
            role: MessageRole.user,
            parts: const [TextPart('hi')],
          ),
        ],
        _buildConfig(maxTokens: 8),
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
        if (e is AiHttpException) {
          _testResult = e.readableMessage;
        } else if (e is AiProtocolException) {
          _testResult = e.message;
        } else {
          final s = e.toString();
          if (s.contains('SocketException')) {
            _testResult = '网络连接失败，请检查网络或代理';
          } else if (s.contains('HandshakeException')) {
            _testResult = 'TLS 握手失败，可能是代理证书问题';
          } else {
            _testResult = s;
          }
        }
      });
    } finally {
      client.close();
      if (mounted) setState(() => _testing = false);
    }
  }

  void _save() {
    if (!_canSave) return;
    widget.onSaved?.call(_buildConfig());
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('已保存'),
        duration: Duration(seconds: 1),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: 'AI 渠道',
      subtitle: 'API Key 只存在本机，不会上传',
      onBack: widget.onBack,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          QSpace.page,
          0,
          QSpace.page,
          QSpace.xxl,
        ),
        children: [
          // ---------------- 协议 ----------------
          const QSectionTitle('协议'),
          QStaggeredIn(
            index: 0,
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
            index: 1,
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
                    child: Text(
                      _testResult!,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color:
                            _testOk ? AColors.success : AColors.danger,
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
                  onTap: _canSave ? _test : null,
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
        ],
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
          final oldDefaults =
              ProviderKind.values.map((e) => e.defaultBaseUrl).toList();
          if (oldDefaults.contains(_baseUrlCtrl.text.trim())) {
            _baseUrlCtrl.text = k.defaultBaseUrl;
          }
          _testResult = null;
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