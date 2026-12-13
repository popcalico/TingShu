import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'core/network/bili_client.dart';
import 'core/theme/ting_theme.dart';
import 'pages/player_page.dart';
import 'pages/setup_page.dart';
import 'player/ting_audio_handler.dart';
import 'player/ting_player.dart';
import 'services/app_log.dart';
import 'services/backup_service.dart';
import 'services/family.dart';
import 'services/log_reporter.dart';
import 'services/cache/cache_engine.dart';
import 'services/history.dart';
import 'services/library.dart';
import 'services/nas/nas_source.dart';
import 'services/network_guard.dart';
import 'services/quark/quark_api.dart';
import 'services/recommend_catalog.dart';
import 'services/remote_service.dart';
import 'services/update_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 日志要在一切之前起来：后面任何一处出错都要能记下来。
  // init 自己会吞掉所有异常，不会因为日志挂掉拖住启动。
  await AppLog.instance.init();
  _installErrorHandlers();
  // 网络类型要在任何联网动作之前拿到，否则启动瞬间可能偷偷走流量
  unawaited(NetworkGuard.instance.init());
  AppLog.instance.event('app.start', 'App 启动', data: {
    'version': AppLog.instance.versionName,
    'code': AppLog.instance.versionCode,
    'model': AppLog.instance.model,
  });
  // 老人用手机几乎都是竖着拿，锁竖屏，避免画面转来转去
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  MediaKit.ensureInitialized();

  // 媒体会话必须在界面起来之前建好，且要包一层 AudioServiceWidget：
  // 通知栏/锁屏的控件全部挂在媒体会话上，会话建得晚，第一回播放就没有通知，
  // 点通知也回不到 App（这是"通知栏没内容"的两个直接原因）。
  final handler = await _initAudioService();
  runApp(AudioServiceWidget(child: TingApp(audioHandler: handler)));

  // 日志上报：不再"只在启动发一次"。
  //
  // 老人白天听一整天，手机可能在晚上被系统杀掉——只在启动时发，
  // 这一整天的记录就一条都上不去。现在三个触发点叠加：
  //   1. 启动后 4 秒发一次（不和启动抢网络）
  //   2. App 活着时每 3 分钟看一眼（播放时引擎是活的，后台也在跑）
  //   3. 出错、回前台、开始播放时额外催一次
  LogReporter.instance.startAuto();
  AppLog.instance.onErrorLogged = () {
    LogReporter.instance.reportSoon(delay: const Duration(seconds: 8));
  };
  LogReporter.instance.reportSoon(delay: const Duration(seconds: 4));

  // 推荐名录先在后台更新一份，点"推荐一本"时就是现成的
  unawaited(RecommendCatalog.instance.ensureFresh());

  // 远程"拉回来"：每 10 秒问一次有没有家属下发的指令。
  // 老人误触之后，这是唯一能在电话外面把他救回原位的办法。
  unawaited(RemoteService.instance.start());
}

/// 把崩溃记进日志。老人手机上出问题，光看"闪退了"没法定位，
/// 至少要留下异常栈的前几行。
void _installErrorHandlers() {
  final prev = FlutterError.onError;
  FlutterError.onError = (details) {
    AppLog.instance.error(
      'crash.flutter',
      details.exceptionAsString(),
      data: {
        'stack': details.stack?.toString().split('\n').take(6).join(' | '),
        if (details.library != null) 'where': details.library,
      },
    );
    prev?.call(details);
  };

  WidgetsBinding.instance.platformDispatcher.onError = (e, st) {
    AppLog.instance.error(
      'crash.platform',
      '$e',
      data: {'stack': st.toString().split('\n').take(6).join(' | ')},
    );
    return true;
  };
}

/// 建立系统媒体会话。失败不阻断使用——前台照样能出声，只是锁屏没控件。
Future<BaseAudioHandler?> _initAudioService() async {
  try {
    final handler = await AudioService.init(
      builder: () => TingAudioHandler(),
      config: const AudioServiceConfig(
        // 渠道 ID 必须和 MainActivity.ensureAudioChannel() 里的一致。
        // 用 v2 是因为 v1 被插件建成了 IMPORTANCE_LOW，而 Android 不允许
        // 改已有渠道的重要性——只能换新渠道，否则永远升不上来。
        androidNotificationChannelId: 'cn.tingshu.audio.v2',
        androidNotificationChannelName: '评书播放',
        androidNotificationChannelDescription: '正在播放的评书，可暂停、上一回、下一回',
        // 必须是纯白剪影的单色图标，用彩色 launcher 图标在多数机型上会显示成白块
        androidNotificationIcon: 'drawable/ic_stat_tingshu',
        // 暂停时不退出前台服务：暂停后通知必须还在，老人才能一键继续。
        // （androidNotificationOngoing 要求 stopForegroundOnPause=true，
        //   那会让"暂停即消失通知"，对老人是倒退，所以不用 ongoing。）
        androidStopForegroundOnPause: false,
        androidNotificationClickStartsActivity: true,
        androidResumeOnClick: true,
        // 通知/锁屏封面压到 400px：B 站原图动辄两三千像素，
        // 低端机解码大图会直接 OOM 闪退。
        artDownscaleWidth: 400,
        artDownscaleHeight: 400,
        // 和播放页的 ±15 秒保持一致
        rewindInterval: Duration(seconds: 15),
        fastForwardInterval: Duration(seconds: 15),
      ),
    );
    TingPlayer.instance.attachHandler(handler);
    return handler;
  } catch (e) {
    debugPrint('[audio_service] 初始化失败：$e');
    return null;
  }
}

class TingApp extends StatelessWidget {
  const TingApp({super.key, this.audioHandler});

  final BaseAudioHandler? audioHandler;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '听评书',
      debugShowCheckedModeBanner: false,
      theme: buildTingTheme(),
      home: const BootPage(),
      builder: (context, child) {
        // **忽略系统的字体放大**。
        //
        // 以前是把系统倍数限制在 1.25 倍，实测在老人机上不行：
        // 系统字体调到"特大"时，21sp 正文被放大到 26sp，卡片高度没变，
        // 结果几乎每个字都折成两行——"全部书架"竖着排、"第 12 回"断成两截，
        // 可读性反而比标准字号更差。
        //
        // App 自己的字号（正文 21 / 标题 26 / 大标题 34）已经是按老人视力调过的，
        // 版面也是照这个尺寸排的。所以这里直接把系统倍数吃掉，保证：
        // 文字始终是设计时的一行，不会因为系统设置而错位。
        //
        // 代价：确实需要更大字的人无法再往上调。如果以后要做，
        // 应该做成 App 内的"字体：标准 / 大"三档，同时配套调整行高与卡片高度，
        // 而不是放任系统倍率把版式撑破。
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(textScaler: TextScaler.noScaling),
          child: child ?? const SizedBox.shrink(),
        );
      },
    );
  }
}

/// 启动页：把本地数据读起来再进首页。
///
/// 每一步都有超时和容错——任何一项失败都照常进首页，
/// 不能因为网络或某个存储读不出来就把老人卡在白屏上。
class BootPage extends StatefulWidget {
  const BootPage({super.key});

  @override
  State<BootPage> createState() => _BootPageState();
}

class _BootPageState extends State<BootPage> with WidgetsBindingObserver {
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 本地数据如果比启动等待更晚读完，也要能自己刷出来——
    // 不能因为"那一刻还没读完"就把用户丢进首次配置向导。
    Library.instance.addListener(_onLibrary);
    _boot();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Library.instance.removeListener(_onLibrary);
    super.dispose();
  }

  void _onLibrary() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 退到后台/锁屏时立刻存进度，防止进程被系统回收丢位置
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      unawaited(TingPlayer.instance.saveNow());
      // 退到后台顺手把书架存一份到公共目录：进程随时可能被系统杀掉，
      // 这就是"最后一次可靠落盘"。
      unawaited(BackupService.instance.saveNow());
      // 退后台前把日志推一次：很多 ROM 会在锁屏几分钟后冻结进程，
      // 冻结之后就再也发不出去了。这一次是"最后的窗口"。
      unawaited(LogReporter.instance.reportNow());
    } else if (state == AppLifecycleState.resumed) {
      // 回到前台：解锁/切回来时顺手补发（可能刚有网、或刚从冻结里醒来）
      LogReporter.instance.reportSoon(delay: const Duration(seconds: 5));
      // 网络类型也重新问一次：后台被冻结期间切换 WiFi/流量，
      // EventChannel 的事件可能已经丢了，回来不重问就会拿着旧值判断。
      unawaited(NetworkGuard.instance.ensureFresh(force: true));
    }
  }

  Future<void> _boot() async {
    // 本地数据单独 await（带一次重试），不跟其它服务挤在一个总超时里。
    //
    // 之前是四件事一起 `Future.wait(...).timeout(8s)`：升级后第一次启动要
    // dexopt，很容易超过 8 秒。超时后界面判定"没配置过"，直接弹首次向导，
    // 用户一按"跳过"就把**还没读进来的空书架**写回磁盘——真数据就这么没了。
    // 现在：书架没读完就不往下走，`Library._save` 也加了 `_ready` 守卫。
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        await Library.instance.load().timeout(const Duration(seconds: 10));
        if (Library.instance.ready) break;
      } catch (_) {}
    }

    try {
      await Future.wait([
        QuarkApi.instance.load(),
        NasSource.instance.load(),
        CacheEngine.instance.load(),
        PlayHistory.instance.load(),
        UpdateService.instance.load(),
        Family.instance.load(),
      ]).timeout(const Duration(seconds: 8));
      // 家庭/设备/版本请求头：日志、远程、名录统一带上
      LogReporter.extraHeaders = () => Family.instance.headers();
    } catch (_) {}

    try {
      await BiliClient.instance.initLocal().timeout(const Duration(seconds: 5));
    } catch (_) {}

    // 书架/设置的备份：先挂上"有变化就存一份"的钩子，
    // 再看本地是不是空的（重装、换机、被清过）——是的话从公共目录恢复。
    // 恢复失败不影响启动，照常进首页/向导。
    BackupService.instance.init();
    try {
      await BackupService.instance
          .restoreIfFresh()
          .timeout(const Duration(seconds: 3));
    } catch (_) {}

    // 装完新版本第一次打开就补一份备份：万一这次升级把数据清了，
    // 用户还有下一份能恢复的东西（限频在服务里，一次启动最多写一次）。
    BackupService.instance.schedule();

    // 清掉旧版本留下的安装包（每个 36MB，不清理会越堆越多）。
    // 不 await，不阻塞启动。
    unawaited(UpdateService.instance.cleanupOldPacks());

    // 通知权限不再在这里静默申请——统一交给首次配置向导，
    // 让家属在同一页里把通知、后台、安装三项一次配完。

    if (!mounted) return;
    setState(() => _ready = true);
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Scaffold(
        backgroundColor: TingColors.bg,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '听评书',
                style: TextStyle(
                  fontSize: 46,
                  fontWeight: FontWeight.w700,
                  color: TingColors.primary,
                  letterSpacing: 6,
                ),
              ),
              SizedBox(height: 30),
              SizedBox(
                width: 34,
                height: 34,
                child: CircularProgressIndicator(strokeWidth: 3, color: TingColors.primary),
              ),
            ],
          ),
        ),
      );
    }
    // 数据还没读完就先留在启动页：这时候 setupDone 一定是 false，
    // 放进去等于把"还没读到"误判成"没配置过"。
    if (!Library.instance.ready) {
      return const Scaffold(
        backgroundColor: TingColors.bg,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '听评书',
                style: TextStyle(
                  fontSize: 46,
                  fontWeight: FontWeight.w700,
                  color: TingColors.primary,
                  letterSpacing: 6,
                ),
              ),
              SizedBox(height: 30),
              SizedBox(
                width: 34,
                height: 34,
                child: CircularProgressIndicator(strokeWidth: 3, color: TingColors.primary),
              ),
            ],
          ),
        ),
      );
    }
    if (!Library.instance.setupDone) return const SetupPage();
    // 首页就是播放页：打开就能听，不再先看一张"继续收听"卡片。
    return const PlayerPage(root: true);
  }
}
