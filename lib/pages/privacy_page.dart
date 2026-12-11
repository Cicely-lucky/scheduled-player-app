import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

/// 首次启动隐私政策确认页。
///
/// 华为应用市场「用户隐私」审核意见整改：首次启动必须明确提示用户阅读
/// 隐私政策，用户主动点「同意并继续」后方可进入主界面；未同意前不进入
/// 任何功能页。同意状态持久化，之后不再重复弹出。
class PrivacyGatePage extends StatelessWidget {
  const PrivacyGatePage({super.key, required this.onAgreed});

  /// 同意后由父组件切换 home，避免下次启动再弹。
  final VoidCallback onAgreed;

  static const _agreeKey = 'privacy_agreed_v1';
  static const _policyUrl =
      'https://xiaoyun-alarm-privacy.app.workbuddy.host/?sharecode=DWMYQJ2ZGQ';

  /// 读取用户是否已同意隐私政策
  static Future<bool> isAgreed() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_agreeKey) ?? false;
  }

  Future<void> _agree() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_agreeKey, true);
    onAgreed();
  }

  Future<void> _openPolicy() async {
    try {
      await launchUrl(
        Uri.parse(_policyUrl),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      // 无浏览器时静默：正文已展示核心承诺，不阻塞同意流程
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFE8F6FC),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 40),
            child: Container(
              padding: const EdgeInsets.fromLTRB(24, 30, 24, 26),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(26),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF38BDF8).withOpacity(0.10),
                    blurRadius: 28,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 62,
                      height: 62,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE0F2FE),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(18),
                        child: Image.asset(
                          'assets/logo/logo_1024.png',
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  const Center(
                    child: Text(
                      '欢迎使用小云定时听',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    '在开始使用前，请您阅读并同意《隐私政策》。',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      height: 1.6,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                  const SizedBox(height: 14),
                  _buildPoint('本应用不收集任何个人信息，无需注册登录。'),
                  _buildPoint('您创建的定时任务仅保存在本机，不上传服务器。'),
                  _buildPoint('导入的音视频文件只在本机播放，不会外传。'),
                  const SizedBox(height: 18),
                  GestureDetector(
                    onTap: _openPolicy,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF0F9FF),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.description_outlined,
                              size: 18, color: Color(0xFF0284C7)),
                          SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              '阅读完整《隐私政策》',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF0284C7),
                              ),
                            ),
                          ),
                          Icon(Icons.open_in_new,
                              size: 16, color: Color(0xFF0284C7)),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0F172A),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24),
                        ),
                      ),
                      onPressed: _agree,
                      child: const Text(
                        '同意并继续',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    height: 44,
                    child: TextButton(
                      onPressed: () => SystemNavigator.pop(),
                      child: const Text(
                        '不同意，退出应用',
                        style: TextStyle(
                          fontSize: 13,
                          color: Color(0xFF94A3B8),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPoint(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.check_circle,
              size: 16, color: Color(0xFF38BDF8)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 12,
                height: 1.5,
                color: Color(0xFF0F172A),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
