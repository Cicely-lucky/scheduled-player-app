import 'dart:convert';

import 'package:android_alarm_manager_plus/android_alarm_manager_plus.dart';
import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/task.dart';
import '../storage/task_store.dart';
import '../widgets/player_page.dart';

/// 全屏通知插件单例（后台闹钟 isolate 中也用它发全屏提醒）
final FlutterLocalNotificationsPlugin notifications =
    FlutterLocalNotificationsPlugin();

/// 闹钟回调入口（必须为带 entry-point 注解的顶层函数，后台 isolate 执行）
@pragma('vm:entry-point')
void scheduledPlayerCheck() {
  Scheduler.check();
}

/// 精确闹钟调度器
///
/// 机制（替代原 workmanager 15 分钟轮询，根治"任务时刻被轮询相位跳过"问题）：
/// 1. scheduleNext()：扫描所有启用任务，算出最近一次触发时刻，用 AlarmManager
///    一次性精确闹钟（setExactAndAllowWhileIdle + RTC_WAKEUP）调度到那一秒；
/// 2. 到点回调 check()：找出该时刻应触发的任务并执行，然后立刻调度下一次；
/// 3. 每次执行后重新调度，环环相扣，任务时间即触发时间（秒级精度）。
class Scheduler {
  static const int _alarmId = 10001;

  /// 由全屏通知拉起 App 时，待执行的任务 id（HomePage 启动时消费）
  static int? pendingTaskId;

  /// 全局导航 key（通知点击后跳转播放页用），由 main 注入
  static GlobalKey<NavigatorState>? navKey;

  /// 通知渠道 id
  static const String _channelId = 'alarm_channel';
  static const String _muteChannelId = 'alarm_channel_mute';

  /// 调度状态（主 isolate 更新，首页展示）：
  /// 让用户直接看到"闹钟是否注册成功、注册到几点"，
  /// 出错也不再静默，方便定位"定时不生效"问题。
  static String status = '未调度';

  /// 通知链路自检结果（App 启动时在主 isolate 里实测一次发通知，
  /// 结果显示在首页）：闹钟触发后最终靠通知提醒用户，这条链路
  /// 是否正常直接决定"到点有没有反应"。
  static String notifSelfTest = '';

  /// 自检通知的 id（与任务 id 空间区分开）
  static const int _selfTestId = 999999;

  /// App 启动早期调用（main 的 runApp 之前）：
  /// 轻量初始化通知插件，取出"点击通知冷启动 App"的待执行任务 id。
  ///
  /// 关键修复：此前 pendingTaskId 在 runApp 之后的异步流程里才赋值，
  /// 首页 initState/_reload 往往先执行完 _consumePending（此时拿到
  /// null），用户点击通知冷启动 App 后任务被静默丢弃。
  /// 通知插件初始化仅几十毫秒，放在 runApp 前不会阻塞首帧。
  static Future<int?> prepareLaunch() async {
    await _ensureNotifications();
    return handleLaunchPayload();
  }

  /// App 启动时初始化：通知渠道 + Android 13+ 通知权限 + 通知自检 + 首次调度
  static Future<void> init() async {
    await _initNotifications();
    await _selfTestNotifications();
    await scheduleNext();
    await _syncSelfHeal();
  }

  /// 通知原生侧做一次自愈核验：
  /// 1. 确保心跳自检任务（每 4 小时检查闹钟是否被系统清掉）处于运行状态；
  /// 2. 补建任何已丢失的闹钟。
  ///
  /// 背景：闹钟会在「重启手机 / 覆盖安装新版本 / 被系统强制停止 / ROM 悄悄
  /// 回收」时被清空，此前只有"用户主动打开 App"能恢复，所以长期不打开就
  /// 静默失效（用户表现为"用一段时间就不定时播放了，编辑保存又好了"）。
  /// 现在开机、升级、改系统时间都有广播自愈，这里再补上"每次打开 App 顺手核验"。
  static Future<void> _syncSelfHeal() async {
    try {
      final intent = AndroidIntent(
        action: 'com.cici.scheduledplayer.SELF_HEAL_SYNC',
        package: 'com.cici.scheduledplayer',
        componentName: 'com.cici.scheduledplayer.PlaybackReceiver',
      );
      await intent.sendBroadcast();
      debugPrint('SP-Alarm self-heal sync sent');
    } catch (e) {
      debugPrint('SP-Alarm self-heal sync error: $e');
    }
  }

  /// 前台通知自检：启动时用与闹钟提醒相同的渠道发一条测试通知，
  /// 3 秒后自动撤掉。成功与否写入 [notifSelfTest] 并打日志。
  /// 之前"闹钟响了但毫无反应"的根因是通知在原生层静默失败
  /// （错误被 Dart 端 catch 吞掉），自检让这类问题当场暴露。
  static Future<void> _selfTestNotifications() async {
    try {
      const details = AndroidNotificationDetails(
        _channelId,
        '定时任务提醒',
        channelDescription: '定时任务到点提醒',
        importance: Importance.max,
        priority: Priority.high,
        category: AndroidNotificationCategory.alarm,
        visibility: NotificationVisibility.public,
      );
      await notifications.show(
        _selfTestId,
        '通知自检',
        '通知通道正常，3 秒后自动消失',
        const NotificationDetails(android: details),
      );
      notifSelfTest = '通知自检通过';
      debugPrint('SP-Alarm self-test passed');
      // 3 秒后自动撤掉自检通知（避免停留在状态栏）
      Future.delayed(const Duration(seconds: 3), () async {
        try {
          await notifications.cancel(_selfTestId);
        } catch (_) {}
      });
    } catch (e) {
      notifSelfTest = '通知自检失败：$e';
      debugPrint('SP-Alarm self-test error: $e');
    }
  }

  static Future<void> _initNotifications() async {
    await _ensureNotifications();
    // Android 13+ 需要通知权限才能弹全屏提醒（仅主 isolate 请求一次）
    await notifications
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
  }

  /// 初始化通知插件（幂等：主界面与后台 isolate 均可调用）
  static Future<void> _ensureNotifications() async {
    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const init = InitializationSettings(android: androidInit);
    try {
      await notifications.initialize(
        init,
        onDidReceiveNotificationResponse: onNotificationTap,
      );
    } catch (e) {
      // 重复初始化可忽略，但其他错误必须打日志（后台 isolate 是否能初始化
      // 通知插件直接决定"到点有没有提醒"）
      debugPrint('SP-Alarm notif init error: $e');
    }
  }

  /// 计算所有启用任务中最近的下一次触发时刻
  static DateTime? _nextTrigger(DateTime now, List<PlayTask> tasks) {
    DateTime? best;
    for (final t in tasks) {
      if (!t.enabled) continue;
      final at = t.nextRunAt(now);
      if (at == null) continue;
      if (best == null || at.isBefore(best)) best = at;
    }
    return best;
  }

  /// 重新调度最近一个触发点。
  /// 任务新建/编辑/删除/启停后调用（home_page 刷新时自动执行）。
  static Future<void> scheduleNext() async {
    try {
      final tasks = await TaskStore.load();
      final now = DateTime.now();
      // 网址任务走原生闹钟 BAL 直达链路（Android 14+ 二次广播会被
      // Background Activity Launch 策略静默拦截，必须由闹钟广播直接
      // 唤起 receiver 才能合法后台启动 Activity）
      await _syncUrlAlarms(tasks, now);
      final next = _nextTrigger(now, tasks);
      if (next == null) {
        // 任务全部删除/停用后必须取消已注册的闹钟：
        // 否则状态栏残留闹钟图标（alarmClock 样式），到点还会空跑一次回调
        try {
          await AndroidAlarmManager.cancel(_alarmId);
          debugPrint('SP-Alarm cancelled (no due tasks)');
        } catch (e) {
          debugPrint('SP-Alarm cancel error: $e');
        }
        status = '没有待触发的任务';
        return;
      }
      await AndroidAlarmManager.oneShotAt(
        next,
        _alarmId,
        scheduledPlayerCheck,
        // 【华为上架技术降级 2026-12-11】alarmClock 改为 false：
        // true 会画状态栏系统闹钟图标，是审核判"与系统时钟同质化 /
        // 违规使用系统定时器"的直接证据。改后插件内部走 setExact，
        // 原生 UrlAlarmScheduler 仍有自愈链 + 心跳自检兜底。
        // 代价：MIUI 上个别场景可能被 GreezeManager 延迟，靠自愈补回。
        alarmClock: false,
        exact: true, // 准点触发、Doze 省电也唤醒
        wakeup: true, // RTC_WAKEUP：熄屏时唤醒设备
        allowWhileIdle: true,
        rescheduleOnReboot: true, // 重启后自动恢复闹钟
      );
      status = '定时任务已设置：${_fmt(next)} 触发';
      // 注意必须用 ${} 包裹函数调用：$_fmt(next) 只会打印闭包本身
      debugPrint('SP-Alarm scheduleNext -> ${_fmt(next)}');
    } catch (e) {
      // 调度失败不再静默：记录到状态并打日志（logcat 过滤 SP-Alarm）
      status = '调度失败：$e';
      debugPrint('SP-Alarm scheduleNext error: $e');
    }
  }

  static String _fmt(DateTime d) =>
      '${d.month}/${d.day} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  /// 闹钟到点回调（后台 isolate 执行）
  @pragma('vm:entry-point')
  static Future<void> check() async {
    // 后台 isolate 中任何异常都会让回调静默死亡（表现为"到点无反应"），
    // 整体 try/catch 并打日志，logcat 过滤 SP-Alarm 即可看到全过程。
    try {
      debugPrint('SP-Alarm check fired');
      // 后台 isolate 是独立环境，重新初始化通知插件（幂等）
      await _ensureNotifications();
      final now = DateTime.now();
      final dayKey = _ymd(now);
      final tasks = await TaskStore.load();
      debugPrint('SP-Alarm tasks loaded: ${tasks.length}');

      // 容错窗口：闹钟实际触发时刻可能有几秒到几分钟的系统偏差
      // （提前/延后触发、系统合并唤醒、进程冷启动耗时），回溯最近
      // 5 分钟内的每个分钟时刻逐一匹配，避免"闹钟 16:46:59 触发但
      // 任务设的是 16:47"这类跨分钟偏差导致任务被永久跳过。
      // 去重按"天 + 时段"（yyyy-MM-dd HH:mm），同一天改时间可再触发。
      final due = <PlayTask>[];
      for (final t in tasks) {
        if (!t.enabled) continue;
        bool hit = false;
        for (var back = 0; back <= 5 && !hit; back++) {
          final m = now.subtract(Duration(minutes: back));
          if (t.shouldRunAt(m)) {
            hit = true;
            break;
          }
        }
        if (!hit) continue;
        // 去重粒度 = 天 + 时段。旧版仅按天去重：任务当天触发过一次后，
        // 修改时间再测被永久跳过（实测 13:33 到点 due:0 的根因）
        final slotKey = '$dayKey ${t.time}';
        if (await TaskStore.wasTriggered(t.id, slotKey)) {
          debugPrint('SP-Alarm skip (already fired at ${t.time}): task ${t.id}');
          continue;
        }
        due.add(t);
      }
      debugPrint('SP-Alarm due tasks: ${due.length}');

      for (final t in due) {
        await TaskStore.markTriggered(t.id, '$dayKey ${t.time}');
        await _execute(t);
      }
    } catch (e) {
      debugPrint('SP-Alarm check error: $e');
    } finally {
      // 关键修复：重排必须放 finally——此前在 try 末尾，执行中任何异常
      // （读存储失败、广播失败等）都会跳过重排，导致两条链同时断裂，
      // 表现为"播放一次后再也不触发"。scheduleNext 内部自带 try/catch，
      // 此处再包一层保证 finally 本身绝不抛出。
      try {
        await scheduleNext();
      } catch (e) {
        debugPrint('SP-Alarm reschedule-in-finally error: $e');
      }
    }
  }

  /// 执行任务（后台 isolate）：
  /// - 音频文件任务（非静音）：拉起原生前台服务直接后台开播，无需点击通知，
  ///   亮屏使用中/锁屏/熄屏均生效（与闹钟 App 到点响铃同机制）
  /// - 网址任务（B 站等）：主通道是 UrlAlarmScheduler 注册的原生闹钟
  ///   （BAL 直达，到点直接拉起 App/浏览器）；此处二次广播仅作备份，
  ///   Android 14+ 可能被 BAL 策略静默拦截（receiver 侧 60 秒去重防双开）
  /// - 视频/静音任务：系统硬限制无法后台自动播，弹提醒，
  ///   用户点击后在【前台】执行（executeTaskById）
  static Future<void> _execute(PlayTask t) async {
    if (t.ct == 'file' && !t.isVideo && !t.mute) {
      if (await _startBackgroundPlayback(t)) {
        debugPrint('SP-Alarm background playback started (task ${t.id})');
        return; // 已自动开播，不再弹"点击播放"通知
      }
      // 广播失败兜底：退回通知点击方案
    }
    if (t.ct == 'url') {
      // 优先尝试到点直接拉起 B 站/浏览器（闹钟临时白名单窗口允许后台
      // 启动 Activity）；发送广播异常才退回通知点击方案
      if (await _startBackgroundOpenUrl(t)) {
        debugPrint('SP-Alarm background open url started (task ${t.id})');
        return;
      }
      await _showAlarm(t, '定时任务「${t.name}」已到点，点击打开网址');
    } else {
      await _showAlarm(t, '定时任务「${t.name}」已到点，点击开始播放');
    }
  }

  /// 同步网址任务的原生闹钟（全量：新增/刷新/取消）。
  ///
  /// 通过显式广播下发 JSON 列表给 PlaybackReceiver → UrlAlarmScheduler：
  /// - 广播方式主 isolate / 后台 isolate 都能发（MethodChannel 在后台
  ///   isolate 的引擎上没有注册 handler，不可用）；
  /// - 原生侧持久化已注册 id，差异取消失效闹钟；
  /// - 每个闹钟用 setExactAndAllowWhileIdle（上架版，无状态栏图标）
  ///   + PendingIntent 注册；无精确权限时原生侧回退 setWindow 兜底。
  static Future<void> _syncUrlAlarms(List<PlayTask> tasks, DateTime now) async {
    try {
      final list = <Map<String, dynamic>>[];
      for (final t in tasks) {
        if (!t.enabled || t.ct != 'url') continue;
        final at = t.nextRunAt(now);
        if (at == null) continue;
        list.add({
          'id': _notifId(t.id),
          'at': at.millisecondsSinceEpoch,
          'url': t.url,
          // 重复规则一并下发：原生闹钟触发后自行重排下一次，
          // 不再依赖 Dart 后台 isolate 存活（双链解耦的根治方案）
          'freq': t.freq, // daily | weekly | date
          'days': t.days.toList(), // 1=周一 ... 7=周日
          'time': t.time, // "HH:mm"
          'date': t.date, // freq=date 时的日期
        });
      }
      final intent = AndroidIntent(
        action: 'com.cici.scheduledplayer.SYNC_URL_ALARMS',
        package: 'com.cici.scheduledplayer',
        // 必须用完整类名（插件原生端不展开 .ClassName 缩写）
        componentName: 'com.cici.scheduledplayer.PlaybackReceiver',
        arguments: <String, dynamic>{'alarms': jsonEncode(list)},
      );
      await intent.sendBroadcast();
      debugPrint('SP-Alarm url alarms synced: ${list.length}');
    } catch (e) {
      debugPrint('SP-Alarm url alarm sync error: $e');
    }
  }

  /// 网址任务到点直接打开（后台启动 Activity）：
  /// 闹钟（setAlarmClock）触发后 App 处于临时白名单窗口，此窗口内系统
  /// 允许后台启动 Activity——与闹钟 App 弹响铃界面同机制。
  /// 注意：广播发送成功不代表 startActivity 成功（异步），MIUI 需开启
  /// "后台弹出界面"权限，失败可在 logcat 过滤 SP-Alarm 定位。
  static Future<bool> _startBackgroundOpenUrl(PlayTask t) async {
    try {
      final intent = AndroidIntent(
        action: 'com.cici.scheduledplayer.OPEN_URL',
        package: 'com.cici.scheduledplayer',
        componentName: 'com.cici.scheduledplayer.PlaybackReceiver',
        arguments: <String, dynamic>{'url': t.url},
      );
      await intent.sendBroadcast();
      return true;
    } catch (e) {
      debugPrint('SP-Alarm open url broadcast error: $e');
      return false;
    }
  }

  /// 后台自动播放（音频文件任务）：
  /// 通过显式广播拉起原生前台服务（PlaybackService）用 MediaPlayer 开播。
  /// 精确闹钟（setAlarmClock）触发后 App 处于临时白名单窗口，
  /// 此时从后台启动前台服务是系统允许的豁免场景。
  static Future<bool> _startBackgroundPlayback(PlayTask t) async {
    try {
      final intent = AndroidIntent(
        action: 'com.cici.scheduledplayer.PLAYBACK_START',
        package: 'com.cici.scheduledplayer',
        // 注意：必须用完整类名。插件原生端 new ComponentName(pkg, cls)
        // 不支持 ".ClassName" 缩写展开，缩写会导致广播找不到接收器
        componentName: 'com.cici.scheduledplayer.PlaybackReceiver',
        arguments: <String, dynamic>{
          'path': t.fileName,
          'title': t.name,
          // loop=0 表示不按次数停止（由 durMin 时长控制）
          'loop': t.auto == 'loop' ? t.loop : 0,
          'durMin': t.auto == 'time' ? t.dur : 0,
          'lockMin': t.lockEnabled ? t.lock : 0,
        },
      );
      await intent.sendBroadcast();
      return true;
    } catch (e) {
      debugPrint('SP-Alarm playback broadcast error: $e');
      return false;
    }
  }

  /// 前台执行任务（通知点击 / 首页消费统一入口）：
  /// - url：前台打开浏览器（无后台启动限制，100% 成功）
  /// - file：进入播放页
  static Future<void> executeTaskById(int id) async {
    final tasks = await TaskStore.load();
    for (final t in tasks) {
      if (t.id != id) continue;
      if (t.ct == 'url') {
        // 09-12 修复：通知点击也统一走原生桥（UrlBridgeActivity）打开。
        // 此前用 url_launcher 裸开，B站旧任务在后台时只是被拉到前台
        // 恢复旧会话，设定的链接被吞。原生桥对 B 站链接会加
        // CLEAR_TASK 强制冷启动到目标视频。
        if (await _startBackgroundOpenUrl(t)) return;
        await _tryOpenUrl(t.url);
      } else {
        final ctx = navKey?.currentContext;
        if (ctx != null) {
          Navigator.push(
              ctx, MaterialPageRoute(builder: (_) => PlayerPage(task: t)));
        }
      }
      return;
    }
  }

  /// 通知点击回调（App 存活/前台时点击通知同样触发，避免任务丢失）
  static void onNotificationTap(NotificationResponse res) {
    final payload = res.payload;
    if (payload == null || !payload.startsWith('play_task_')) return;
    final id = int.tryParse(payload.substring('play_task_'.length));
    if (id != null) executeTaskById(id);
  }

  static Future<bool> _tryOpenUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  /// 通知 id 必须是 32 位 int（Android 系统限制），而任务 id 是毫秒
  /// 时间戳（64 位）。哈希折叠到 31 位正整数；同一任务哈希稳定，
  /// 重复发通知时仍会覆盖旧通知。
  static int _notifId(int taskId) => taskId.hashCode & 0x7FFFFFFF;

  /// 全屏通知（闹钟样式）：全屏弹出，点击携带 payload 拉起 App。
  /// [mute] 为 true 时走静音渠道：只亮屏弹提醒，不响铃不震动。
  static Future<void> _showAlarm(PlayTask t, String body) async {
    final mute = t.mute;
    // 渠道声音属性在创建后不可变，响铃/静音拆两个渠道按需切换
    final details = AndroidNotificationDetails(
      mute ? _muteChannelId : _channelId,
      mute ? '定时任务提醒（静音）' : '定时任务提醒',
      channelDescription: mute ? '到点只亮屏提醒，不响铃不震动' : '定时任务到点提醒',
      importance: Importance.max,
      priority: Priority.high,
      category: AndroidNotificationCategory.alarm,
      fullScreenIntent: true,
      visibility: NotificationVisibility.public,
      playSound: !mute,
      enableVibration: !mute,
    );
    try {
      debugPrint('SP-Alarm showing notification (task ${t.id}, mute=$mute)');
      await notifications.show(
        _notifId(t.id), // 通知 id：任务 id 哈希成 32 位（Android 限制），
        // 此前直接用 64 位毫秒时间戳导致 Invalid argument 异常，通知从未发出
        '定时播放',
        body,
        NotificationDetails(android: details),
        payload: 'play_task_${t.id}',
      );
      debugPrint('SP-Alarm notification shown (task ${t.id})');
    } catch (e) {
      // 通知发送失败绝不再静默：这里是"闹钟响了但毫无反应"的
      // 断点所在（如 invalid_icon / 通知权限被拒等原生错误）
      debugPrint('SP-Alarm show error: $e');
    }
  }

  /// 处理全屏通知点击：返回需要立即执行的任务 id（main 里处理跳转）
  /// 返回 null 表示不是由通知启动。
  static Future<int?> handleLaunchPayload() async {
    final details = await notifications.getNotificationAppLaunchDetails();
    if (details == null || !details.didNotificationLaunchApp) return null;
    final payload = details.notificationResponse?.payload;
    if (payload == null || !payload.startsWith('play_task_')) return null;
    return int.tryParse(payload.substring('play_task_'.length));
  }

  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
