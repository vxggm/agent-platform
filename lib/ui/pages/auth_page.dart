// 登录 / 注册页 —— 照一代 AuthActivity.kt 的真实接口实现。
//
// 【一代的接口规格（逐字核对 UserStore.kt）】
//   发码：POST /api/send_code.php   {email}
//   注册：POST /api/register.php    {username,email,code,password}
//         → data{token,username}（注册即登录）
//   登录：POST /api/login.php       {username,password}
//         → data{token,username}
//         ⚠ 登录用**用户名**，不是邮箱。一代 AuthActivity 的输入框
//           提示语是「用户名或邮箱」，但后端 login.php 只认 username 字段。
//
// 【为什么不做「邮箱登录」】
//   一代后端没有这个能力。硬做一个只会让用户填了邮箱登录失败，
//   然后在界面上看到一个莫名其妙的错误。宁可按真实接口做。
import 'package:flutter/material.dart';

import '../../data/backend_api.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class AuthPage extends StatefulWidget {
  const AuthPage({
    super.key,
    required this.api,
    this.onBack,
    this.onSuccess,
    this.initialRegister = false,
  });

  final BackendApi api;
  final VoidCallback? onBack;
  final VoidCallback? onSuccess;

  /// 打开时直接停在注册页签。
  final bool initialRegister;

  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {
  late bool _register = widget.initialRegister;

  final _user = TextEditingController();
  final _email = TextEditingController();
  final _code = TextEditingController();
  final _pass = TextEditingController();

  bool _busy = false;
  String? _error;

  /// 发码后的倒计时（一代是 60 秒）。
  int _codeLeft = 0;
  bool _sendingCode = false;

  @override
  void dispose() {
    _user.dispose();
    _email.dispose();
    _code.dispose();
    _pass.dispose();
    super.dispose();
  }

  String? _validate() {
    if (_user.text.trim().isEmpty) return '请填写用户名';
    if (_pass.text.isEmpty) return '请填写密码';
    if (_pass.text.length < 6) return '密码至少 6 位';
    if (_register) {
      if (_email.text.trim().isEmpty) return '请填写邮箱';
      if (!_email.text.contains('@')) return '邮箱格式不正确';
      if (_code.text.trim().isEmpty) return '请填写验证码';
    }
    return null;
  }

  Future<void> _sendCode() async {
    if (_sendingCode || _codeLeft > 0) return;
    final email = _email.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _error = '先填一个正确的邮箱');
      return;
    }
    setState(() {
      _sendingCode = true;
      _error = null;
    });
    try {
      await widget.api.sendCode(email);
      if (!mounted) return;
      setState(() => _codeLeft = 60);
      _tick();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('验证码已发送，请查收邮箱')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = _friendly(e));
    } finally {
      if (mounted) setState(() => _sendingCode = false);
    }
  }

  void _tick() {
    Future<void>.delayed(const Duration(seconds: 1), () {
      if (!mounted) return;
      if (_codeLeft <= 1) {
        setState(() => _codeLeft = 0);
        return;
      }
      setState(() => _codeLeft -= 1);
      _tick();
    });
  }

  Future<void> _submit() async {
    final bad = _validate();
    if (bad != null) {
      setState(() => _error = bad);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_register) {
        await widget.api.register(
          username: _user.text.trim(),
          email: _email.text.trim(),
          code: _code.text.trim(),
          password: _pass.text,
        );
      } else {
        await widget.api.login(
          username: _user.text.trim(),
          password: _pass.text,
        );
      }
      if (!mounted) return;
      widget.onSuccess?.call();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = _friendly(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 后端异常翻成人话。
  static String _friendly(Object e) {
    if (e is ApiException) return e.message;
    final s = e.toString();
    if (s.contains('SocketException')) return '网络不通，检查连接后重试';
    if (s.contains('TimeoutException')) return '请求超时，请重试';
    if (s.contains('HandshakeException')) return 'TLS 握手失败';
    return s;
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: _register ? '注册账号' : '登录',
      subtitle: _register ? '邮箱验证码注册，注册即登录' : '使用 Workspace 账号登录',
      onBack: widget.onBack,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
        children: [
          // 页签
          QSegmented(
            items: const ['登录', '注册'],
            index: _register ? 1 : 0,
            onChanged: (i) {
              if (_busy) return;
              setState(() {
                _register = i == 1;
                _error = null;
              });
            },
          ),
          const SizedBox(height: 20),

          _field(
            controller: _user,
            label: '用户名',
            hint: _register ? '设置一个用户名' : '登录用的用户名',
            icon: Icons.person_outline,
          ),
          const SizedBox(height: 12),

          if (_register) ...[
            _field(
              controller: _email,
              label: '邮箱',
              hint: '用于接收验证码',
              icon: Icons.mail_outline,
              keyboard: TextInputType.emailAddress,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _field(
                    controller: _code,
                    label: '验证码',
                    hint: '6 位数字',
                    icon: Icons.verified_outlined,
                    keyboard: TextInputType.number,
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  width: 108,
                  child: Padding(
                    // 和输入框垂直居中对齐
                    padding: const EdgeInsets.only(top: 18),
                    child: QButton(
                      label: _codeLeft > 0
                          ? '${_codeLeft}s'
                          : (_sendingCode ? '发送中' : '发验证码'),
                      style: QButtonStyle.outline,
                      expand: true,
                      onTap: _sendCode,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
          ],

          _field(
            controller: _pass,
            label: '密码',
            hint: '至少 6 位',
            icon: Icons.lock_outline,
            obscure: true,
          ),

          if (_error != null) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AColors.dangerSoft,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.error_outline, size: 16, color: AColors.danger),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _error!,
                      style: TextStyle(fontSize: 12, color: AColors.danger),
                    ),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 22),
          QButton(
            label: _busy
                ? '请稍候…'
                : (_register ? '注册并登录' : '登录'),
            pill: true,
            expand: true,
            loading: _busy,
            enabled: !_busy,
            onTap: _submit,
          ),
          const SizedBox(height: 12),
          Center(
            child: TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                        _register = !_register;
                        _error = null;
                      }),
              child: Text(
                _register ? '已有账号？去登录' : '没有账号？去注册',
                style: TextStyle(fontSize: 13, color: AColors.muted),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    TextInputType? keyboard,
    bool obscure = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6),
          child: Text(
            label,
            style: TextStyle(fontSize: 12, color: AColors.muted),
          ),
        ),
        TextField(
          controller: controller,
          keyboardType: keyboard,
          obscureText: obscure,
          enabled: !_busy,
          style: TextStyle(fontSize: 14, color: AColors.ink),
          decoration: InputDecoration(
            hintText: hint,
            prefixIcon: Icon(icon, size: 18, color: AColors.muted),
            filled: true,
            fillColor: AColors.surfaceAlt,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide.none,
            ),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          ),
        ),
      ],
    );
  }
}