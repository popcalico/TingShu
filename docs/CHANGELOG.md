# 听评书 · 完整更新日志

> 面向两类读者：
> 1. **回溯**——某个功能是哪一版加的、某次故障是哪一版修的；
> 2. **接手**——另一个 agent / 开发者快速搞清"现在是什么状态、哪些坑已经踩过"。
>
> 日常流水账在 [01-工作日志](./01-工作日志.md)（按阶段、含推理过程）；
> 本文件是**按版本**整理的索引，两者互补。

## 0. 先看这里

### 0.1 当前状态（2026-11-29）

| 项 | 值 |
|---|---|
| 标准线 stable | **1.1.35（versionCode 39）**（2026-11-29 转正） |
| 测试线 beta | **1.1.37（versionCode 41）** |
| 包名 / 签名 | `cn.tingshu.app` / `CN=TingShu`（`android/app/tingshu-release.jks`） |
| 仓库 | https://github.com/popcalico/TingShu （public） |
| 工程根 | `E:\pingshu\src`（git 仓库）；`E:\pingshu\安装包` 归档；`E:\pingshu\签名备份` |
| 更新服务器 | https://ali.popcalico.top/tingshu/ （阿里云 + Docker nginx） |
| 设备日志服务 | https://ali.popcalico.top/tingshu-log/ （systemd `tingshu-log`，本机 8790） |
| 推荐名录 | https://ali.popcalico.top/tingshu/recommend.json |
| 测试 | `flutter test` → **108 个用例全绿** |

> **发版纪律（重要）**：标准线已给老人实际使用。**没有明确指示，只推 beta，不动 stable。**

### 0.2 版本号规则

- `pubspec.yaml` 写 `versionName+versionCode`，例如 `1.1.28+32`
- 版本号连续：**versionCode = 次版本号 + 4**（1.1.1 → 5，1.1.30 → 34）
- **只发通用包**，不用 `--split-per-abi`：它会按 ABI 重写 versionCode（如 2001），
  导致更新判断错乱（详见 §6 坑 1）
- 两条线在服务端完全独立：`version.json`+`tingshu.apk` / `version-beta.json`+`tingshu-beta.apk`

### 0.3 通道与发布方式

```bash
cd E:\pingshu\src
./tools/publish.sh "改了什么" --beta      # 只推测试线（默认）
./tools/publish.sh "改了什么" --both      # 两条线同版本（仅机制变更时用，需明确要求）
TS_HOST=... TS_PWD=... python tools/deploy_server.py --stable   # 单独推标准线
```

`publish.sh` 会：跑 `ensure_media_kit_jars.sh` 补 libmpv jar → 构建 → 校验 versionCode →
写 `server/version(-beta).json` → 调 `deploy_server.py` 上传并自检（200 / Range 206）。

---

## 1. 版本总览

| versionCode | versionName | 日期 | 通道 | 一句话 |
|---:|---|---|---|---|
| 1 | 1.0.0 | 11-20 | — | 从 abts 改造，只做评书 + 适老化，首个可用包 |
| 2–3 | — | 11-20 | — | 自动更新链路联调（内部迭代，未单独发说明） |
| 4 | 1.1.0 | 11-20 | — | 通知栏/锁屏媒体控件 + 私服自动更新上线 |
| 5 | 1.1.1 | 11-20 | — | 首次配置一次配完三项权限；更新全链路验证通过 |
| 6–8 | 1.1.2–1.1.4 | 11-20 | — | 更新弹窗文案/权限联调（内部迭代） |
| 9 | 1.1.5 | 11-20 | stable | 删掉误导性设置项；更新改"一键全自动"；清理旧安装包 |
| 10 | 1.1.6 | 11-20 | beta | 去底部栏、菜单收右上；新增 stable/beta 双线 |
| 11 | 1.1.7 | 11-20 | both | 双线基线对齐（同一 versionCode，可互切不判降级） |
| 12 | 1.1.8 | 11-20 | beta | 夸克多层目录递归；「推荐一本」 |
| 13 | 1.1.9 | 11-20 | beta | 书架末尾推荐入口；修长文件夹名把设置行挤成竖排 |
| 14 | 1.1.10 | 11-21 | beta | 修媒体控件**闪退**；长回目改**边听边存** |
| 15 | 1.1.11 | 11-21 | beta | 「清除全部数据（模拟新机）」 |
| 16 | 1.1.12 | 11-21 | beta | 通知渠道改 DEFAULT（部分 ROM 锁屏不显示）+ 发测试通知 |
| 17 | 1.1.13 | 11-22 | beta | 网盘"书/卷"两级识别 + 添加页分组/整组加入；调试项收进 beta |
| 18–20 | 1.1.14–1.1.16 | 11-22 | beta | 书架备份/恢复迭代（内部迭代） |
| 21 | 1.1.17 | 11-22 | beta | 书架/设置自动备份到公共目录，可一键恢复 |
| 22 | 1.1.18 | 11-22 | beta | 修"更新后变新机"：启动未读完就写盘，空书架覆盖真数据 |
| 23 | 1.1.19 | 11-22 | beta | 播放诊断（设置→调试），定位夸克播不了 |
| 24 | 1.1.20 | 11-22 | beta → **stable(11-28)** | 修夸克取直链返回数组导致的类型异常（所有夸克内容受影响） |
| 25 | 1.1.21 | 11-22 | beta | NAS（WebDAV）接入：设置页 + 添加页第三个来源 |
| 26 | 1.1.22 | 11-22 | beta | NAS 地址容错（自动补协议/IPv6）、502/证书/端口的明确提示 |
| 27 | 1.1.23 | 11-22 | beta | 修 NAS 扫描为空：尾斜杠 301、文件名二次解码、作者目录误判为卷 |
| 28 | 1.1.24 | 11-22 | beta | 搜索（先本地后网络）、书架多选删除、播放页精简 +「不喜欢换一本」 |
| 29 | 1.1.25 | 11-22 | beta | 「不喜欢」在书架只有一本时点不动 → 自动去网上找一本 |
| 30 | 1.1.26 | 11-22 | beta | 提示条改白底圆角、2.2 秒、不排队 |
| 31 | 1.1.27 | 11-22 | beta | 设备日志：采集/上报/服务端/可视化回读，多设备区分 |
| 32 | 1.1.28 | 11-23 | beta → **stable(11-28)** | 播放历史（按天分组、点一下接着听） |
| 33 | 1.1.29 | 11-28 | beta | 字体不再跟随系统放大；推荐改标准名录；日志多点回传 |
| 34 | 1.1.30 | 11-28 | beta | 名录可在手机上查看/编辑/同步；设备日志稳定 ID + 重命名/删除 |
| 35 | 1.1.31 | 11-29 | beta | 「只用 WiFi 联网」开关（默认开）；签名补 v3、缺证书不再退 debug |
| 36 | 1.1.32 | 11-29 | beta | 修"用了流量还是能播"：联网判定改为每次现问 + HTTP 层硬闸 + 网络检测入口 |
| 37 | 1.1.33 | 11-29 | beta | 推荐一本/换一本不再空转整个名录；预取从 2 回提到 10 回（流量下 3 回） |
| 38 | 1.1.34 | 11-29 | beta | 修带按钮的提示条永不消失（压在"下一回"上） |
| 39 | 1.1.35 | 11-29 | beta → **stable(11-29)** | 缓存目录被系统清掉后能自愈；复核后转正 |
| 40 | 1.1.36 | 11-30 | beta | 主界面只留播放；推荐收进菜单；日志详情带版本/存储/缓存清单；**远程恢复**；联网判断即时 |
| 41 | 1.1.37 | 11-30 | beta | 修缓存清单"已缓存回数"显示 0（字段名 count/cached 不一致） |

> 标记"内部迭代"的版本：当时为了联调连续 bump 了几次 build 号，没有面向用户的发布说明。
> 代码层面的改动已合并进后续正式版本的描述里。

---

## 2. 逐版详情

### 1.0.0（1）· 2026-11-20 · 初版

**做了什么**

- 以 `github.com/fengqiao57/abts`（B 站音频播放器）为底改造，**保留 Flutter**：
  B 站的 WBI 签名与风控逻辑复杂，重写风险大于收益
- 砍到只剩评书：去掉分区、直播、弹幕、评论；首页只有一块「继续收听」
- 适老化基调：正文 21sp、主按钮高 72dp（播放大按钮 140dp）、高对比浅色、无深色模式
- **音频先落盘再播**：B 站直链要带 Cookie/Referer，否则 403

**构建基线（至今未变）**

JDK 17 · Gradle 9.5 · AGP 9.3.1 · Kotlin 2.4.20 · minSdk 24 / targetSdk 36 ·
NDK 28.2 需手动装 · 依赖走国内镜像（`env.sh` 里 `PUB_HOSTED_URL` / `FLUTTER_STORAGE_BASE_URL`）

**产物**：`cn.tingshu.app` / versionCode 1；签名 `tingshu-release.jks`（密码 `tingshu2026`，**丢了无法覆盖升级**）

### 1.1.0（4）· 11-20 · 通知栏 + 私服更新

- `AudioService.init` 必须在 `runApp` 之前，界面用 `AudioServiceWidget` 包裹
- 通知小图标用白色剪影 `res/drawable/ic_stat_tingshu.xml`；
  `androidStopForegroundOnPause:false`（暂停后通知要留着，老人才能一键继续）
- 通知文案改为 `title=书名 / artist=第X回 / album=作者`——折叠视图只有两行，
  老人要先看到"是哪本书"，而不是"第 2 回 + 某个 UP 主"
- `TingChapter.numbered` 加规则：标题是纯数字（`001`）时直接返回"第 N 回"，不叠前缀
- 自动更新骨架：服务器放 `version.json` + `apk`，启动时比对 versionCode
- `tools/publish.sh`：一条命令完成构建、校验、写清单

### 1.1.1（5）· 11-20 · 权限一次配完

- 首次配置向导（通知 / 后台运行 / 安装未知应用），`Library.setupDone` 落标记
- 三项权限统一封装 `services/device_perms.dart`
- 实测 4 → 5 的完整更新链路（下载、安装、Auth 页返回自动续下载）

> 之后 1.1.2–1.1.4 全是这轮的联调：文案、权限返回、失败重试。无独立说明。

### 1.1.5（9）· 11-20 · 更新改一键

- 设置页删掉"播放源"那一栏：它只决定添加页默认 Tab，却被当成功能开关，纯误导
- 更新弹窗重构为**单弹窗状态机**（`widgets/update_prompt.dart`）：
  有更新 → 下载（带进度）→ 授权页 → **返回自动接着装**，全程不用点第二次
- 每次装完清理旧安装包（每个 36MB，之前堆了 144MB）
- 实测两条路径：权限已有 / 权限缺失（家属装完就走）

### 1.1.6（10）· 11-20 · 双线 + 首页改造

- 去掉底部常驻栏（握持时最易误触），改右上角三横线菜单：添加评书 / 全部书架 / 设置
- `UpdateService` 增加 `UpdateChannel{stable,beta}`，默认 stable；
  **切换通道时清掉"已跳过的版本号"**，否则切过去像没反应
- 服务端两条线文件完全独立

### 1.1.7（11）· 11-20 · 双线基线对齐

- 两条线发同一 versionCode（11），避免 beta 设备切回 stable 被判降级
- 此后标准线长期停在 11，直到 1.1.20

### 1.1.8（12）· 11-20 · 夸克多层目录 + 推荐一本

- 夸克网盘递归拉平（深度 8 / 目录 800 / 文件 3 万 / 150s / 并发 4），复用 `NasScanner`
- 「推荐一本」首版：本地未听过的整本优先 → 网络按评书名家多路搜索 → 播放量排序
- 引入 `TitleKey` 书名指纹（"两本水浒传"只算听过一次）

> 首版推荐踩坑：直接推了《郭德纲单口相声全集》——B 站"播放量高的评书"位置长期被相声占着。
> 之后加 `_notPingshu` 黑名单 + 只认评书演员。

### 1.1.9（13）· 11-20 · 书架推荐入口

- 书架末尾加「推荐一本」；首页听完态也给同样入口
- `widgets/common.dart` 的 `BigRow` 用 LayoutBuilder + value 限宽 45% + 省略号，
  修"长文件夹名把设置行挤成竖排"

### 1.1.10（14）· 11-21 · 闪退 + 边听边存

两个独立问题：

1. **媒体控件闪退**：`_pushState()` 把折叠通知按钮索引写死 `[0,2,4]`，
   但按钮列表随回目位置变化（第一回没"上一回"）。Android 12 及以下构建通知时
   `IndexOutOfBoundsException` → 进程崩溃；13+ 不调用该 API，所以只表现为"控件无效"。
   修法：索引从实际列表现算并过滤。新增 `test/media_controls_test.dart` 穷举 8 种组合
2. **长回目转圈**：原来整回下载完才开播。改为**没缓存时直接流播**，后台同时存盘；
   mpv 报错（403/过期）立即转"下载完再播"，不再干等 8 秒

顺带：`cachedPath()` 原来只查内存索引不查文件，缓存被系统清掉后会把不存在的路径交给播放器。

### 1.1.11（15）· 11-21 · 清除全部数据

- 设置 → 调试 →「清除全部数据 / 模拟新机」，两道确认，清完直接回首次配置页
- 坑一：清完数据"复活"——SharedPreferences 每次写入会把**内存整份**序列化回磁盘，
  清除后只要发生一次写入（切后台存进度）旧数据就整份写回。
  解法：`AppWipe.wiping` 挡住所有写入 + 插件内存 map `clear()`
- 坑二：想"自动重启"结果停在桌面。试过杀进程+AlarmManager、`recreate()`，
  都被 Android 10+ 后台启动限制或 FlutterActivity 引擎生命周期拦住。
  最后改为应用内重建状态 + 跳向导（pid 不变，稳定可预期）

### 1.1.12（16）· 11-21 · 通知渠道

- `audio_service` 硬编码 `IMPORTANCE_LOW`，小米/华为等 ROM 会当"次要通知"：锁屏不显示
- 抢在插件前建渠道并用 DEFAULT；**已删除的渠道 ID 重建会被系统忽略**，
  所以换新 ID `cn.tingshu.audio.v2`
- 自检弹窗增加"发测试通知"，一刀切开"通知看不见"还是"媒体会话没被认到"

### 1.1.13（17）· 11-22 · 书/卷两级识别

- 旧规则"装音频的目录 = 一本书"，在 `书/001/`、`书/CD1/`、`书/001-050/`、`书/第N回/`
  这些摆法下，一层目录就变成一本"书"，一部书裂成上百本
- 改为先建目录树再递归判书；"卷目录"判定加条件（纯数字/区间/CD/第N回只有父目录像书名时才算卷）
- 新增 `part` 字段处理"每张碟从 001 重新编号"；`_cleanTitle` 剥书名前缀编号
- 添加页按文件夹分组、支持「整组加入」，整组加入不跳播放页
- 设置页调试项（清数据/自检/重做向导）只在 beta 显示

### 1.1.14–1.1.16（18–20）· 11-22 · 备份迭代（内部）

书架备份从"只写下载目录"变成"主备份 + 副备份"，处理 MediaStore 记录消失、
`pm clear` 连 `Android/media` 一起删等问题。最终方案见 1.1.17。

### 1.1.17（21）· 11-22 · 书架自动备份

- 主备份 `/sdcard/Android/media/<包名>/听评书/`，副备份 `下载/听评书/`（家属可见、方便迁移）
- 内容：书架（含每本第几回第几秒）、听过清单、首次配置标记、播放源、网盘目录、更新通道
- **不含夸克 Cookie**（公共目录不能放凭证）
- 写入时机：书架变化（限频 2 分钟）/ 退后台 / 启动
- **书架为空而备份里有书时拒绝覆盖**（这是救回数据的唯一一份）
- 恢复：本地"本来什么都没有"时自动恢复；首页空书架会问一句；向导页顶部也有入口

### 1.1.18（22）· 11-22 · 修"更新后变新机"

**根因不是更新流程，是启动竞态**：`Future.wait(4 个 load).timeout(8s)`，
升级后首次启动 dexopt 超时 → `Library._ready` 仍 false、书架空 → 界面判定"没配置过"弹向导 →
用户按跳过 → 任意一次 `_save()` 把**空书架**写回磁盘。

修法三件套（缺一不可）：

1. `Library.load()` 逐项容错、绝不抛异常（坏书架另存 `ts_shelf_broken`）
2. `_save()` 加 `_ready` 守卫：没读完绝不写盘
3. 书架单独 await（10s + 重试）；启动页在 `Library.ready` 之前不进向导，并监听自动刷新

### 1.1.19（23）· 11-22 · 播放诊断

- 设置 → 调试 →「播放诊断」：取直链耗时、直链域名、真实发一次 `Range: bytes=0-2047`，
  报 HTTP 状态/类型/长度/是否支持分段/实际读到多少字节，并给结论，可一键复制
- 实现坑：等待框写成 `await showDialog(...)`，导致后续诊断永远执行不到（卡在"正在检查…"）

### 1.1.20（24）· 11-22 · 修复夸克完全不能播

诊断截图一眼定位：`type 'List<dynamic>' is not a subtype of 'Map?' in type cast`。

- `QuarkApi._request` 把信封里的 `data` 一律按对象强转，但 `/file/download` 返回的是**数组**
- 所以"列目录"正常、**取直链必抛异常** → 所有夸克内容能解析、全都播不了
- 修法：拆成 `_requestRaw`（只解信封、原样返回）+ `_request`（是对象才当对象）；
  `extractDownloadUrl` 同时认 `data: [...]` / `data: {list:[...]}`、`download_url` / `url`
- 6 个测试锁住这几种形状

> **2026-11-28 转正**：直接把已验证的 1.1.20 包推到 stable（不重新构建），标准线从此为 24。

### 1.1.21（25）· 11-22 · NAS 接入

- 新增内容源 `TingSource.nas`；设置页填 WebDAV 地址/账号/选根目录，可测试连接
- 添加评书页第三个 Tab「家里的 NAS」，复用网盘那套"书/卷"识别与分组
- 播放走 WebDAV 文件 URL + Basic 鉴权头，同样支持边听边存
- NAS 功能**只在 beta 显示**（标准版看不到入口）

### 1.1.22（26）· 11-22 · NAS 地址容错

- 地址自动补协议（IP → http、域名 → https），去尾斜杠，支持 IPv6 字面量
- 错误提示细化：502（NAS 关机/WebDAV 没开/隧道断）、405（填成网页端口）、
  自签证书、端口不通
- 当时服务器侧已加 `location /dav/ → 127.0.0.1:6005`（frp TCP → NAS 5005）

### 1.1.23（27）· 11-22 · 修 NAS 扫描为空（三个真因）

用 `tools/nas_probe.dart`（直接 import App 同一套 `WebDavClient`）连真机 NAS，一次定位：

1. **目录请求没带尾斜杠** → fnOS 301 到 `/book/`，而 PROPFIND 不被自动跟随 →
   空响应 → `walk` 当"空目录"静默跳过
2. **文件名二次解码** → `decodeFull` 之后再 `decodeComponent`，Dart 严格校验抛
   `Illegal percent encoding in URI`，整层目录解析失败
3. **纯演员名目录被当"卷"** → `_cleanTitle('袁阔成')` 剥成空 → 判为卷目录 →
   作者名下 14 本书并成 1 本《book》834 回

修完用真实数据验证：848 个文件 → 14 本书，书名/作者/回目全对；音频 `HTTP 206` + `accept-ranges`。

### 1.1.24（28）· 11-22 · 搜索 / 删除 / 播放页

- **搜索**（首页三横线左边放大镜）：先本地（书名 / 演员 / 每一回小标题，同步出结果），
  再网络（B 站）；本地搜索抽成纯函数 `searchShelf`，8 个测试
- **书架多选删除**：「编辑」进入第二层，平时看不到删除按钮；删除会一并清缓存，
  删到正在播的那本先 `player.stop()`
- **播放页**：去掉定时关闭/倍速（实际不用），上一回/下一回放大（72→84，图标 32→40），
  新增「不喜欢这本，换一本」（按书架顺序跳下一本，不删书不记黑名单）

### 1.1.25（29）· 11-22 · 修「不喜欢」点不动

书架只有一本时只弹一句提示就结束，等于按钮没反应。改为：书架没有第二本时
自动走推荐逻辑（排除当前 + 听过的，先本地后网络），25 秒超时后才提示去添加。

顺带修 `ensure_media_kit_jars.sh` 只判断"文件存在"：下载失败会留下 0 字节残骸，
导致"补了 jar 还是构建失败"。改为比较大小。

### 1.1.26（30）· 11-22 · 提示条

- SnackBar 主题从近黑底 + 21sp 改为白底 + 描边 + 圆角 16 + 19sp
- 新增 `showTip()`：默认 2.2 秒，先 `hideCurrentSnackBar()` 顶掉上一条（不再排队成 8 秒）；
  带操作按钮的保留 4 秒
- 13 处调用统一替换

### 1.1.27（31）· 11-22 · 设备日志

- 采集：启动、播放/暂停/上下回/跳回/失败、加书删书、搜索、崩溃（带栈前 6 行）
- 本地按天 jsonl，留 7 天（后改 14 天）；内存环形 400 条给界面
- 上报：`/tingshu-log/report`，游标 `ts_log_sent_at`
- 服务端 `server/log_server.py`（Python 标准库 + systemd），按设备分目录
- 页面：本机流水（可只看错误）/ 服务器多设备（本机蓝框）/ 复制纯文本 / 改设备名

### 1.1.28（32）· 11-23 · 播放历史

- 首页菜单 →「播放历史」，按今天/昨天/日期分组
- **按书收，不按次收**：一部书连听十几回不会刷屏；只留最新一条并更新到最新回
- **真正出声后才记**（点了没放出来的不占一条）
- 点条目回到上次停下的位置；书已删出书架时提示并可跳去添加
- 备份 payload 增加 `history`；「清除全部数据」一并清空
- 10 个测试（去重/排序/上限/持久化/清空/备份/老数据兼容/回目拆分）

> **2026-11-28 转正**：1.1.28 推到 stable（当前标准线）。

### 1.1.29（33）· 11-28 · 字体 / 名录 / 日志频率

**字体**：原来把系统倍率钳到 1.25。老人机常设"特大"（1.5~2.0），21sp 正文变 26sp，
卡片高度没变 → 几乎每个词折两行，可读性反而更差。
改为 `TextScaler.noScaling`（完全忽略系统倍率）。验证 1.5 与 1.0 渲染一致。

**推荐名录**：新增 `RecommendCatalog` + 服务器 `/tingshu/recommend.json`（22 条人工书单）。
点推荐时按名录顺序找，跳过听过/在书架的，最多试 6 条；名录用尽回退到按演员扫播放量。
只存"书名+演员+关键词"，不写死视频 id（会被删/重传）。

**日志回传**：从"只在启动发一次"改为六个触发点（启动 4s / 每 3 分钟 / 出错 8s /
开播 6s / 退后台立即 / 回前台 5s）。
修批次方向 bug：原来取"最后 800 条"，游标一跳中间永久丢失；改为从最老的开始发、自动续发。
本地留存 7 → 14 天。

### 1.1.30（34）· 11-28 · 名录手机端 + 设备日志去重

**名录**：新增 `pages/catalog_page.dart`

- 列表（序号 / 书名 / 演员·备注 / 搜索词）
- 点条目：修改 / 往前放 / 往后放 / 删除；底部：添加一本 / 同步
- 本地修改标 `dirty`（落盘，重启记得）；同步成功才清
- 从服务器更新时若本地有未同步修改，先警告
- 服务端新增 `GET|PUT /catalog`，写入时**同时刷新**静态 `recommend.json`

**设备日志**

- 设备号从"首次启动随机"改为 `a + ANDROID_ID`（**重装不变**）
- 旧随机号存 `ts_device_id_legacy`，上报带 `legacyIds`；服务端 `merge_device()`
  把旧目录 jsonl 追加进新目录后删旧目录（幂等）
- 实测：`d3746f4dd9d9a`(34 条) → `aa04a9d70a8876725`(35 条)，旧目录消失；
  真机 XQ-AT52 升级后同样自动合并（17 → 51 条）
- 列表显示「机型 · 设备号后 4 位」；每行「⋮」→ 重命名（`POST /rename`，
  `renamedAt` 防止被上报冲掉）/ 删除（`DELETE /device`）
- 修 `GET /list` 的 `lastAt`：原来循环开头 `break`，取到的是**最早**一条；
  改为一遍扫完取 max，并按最近活跃排序

### 1.1.31（35）· 11-29 · 只用 WiFi 联网 + 签名加固

**新增「只用 WiFi 联网」开关（默认开）**

- 设置 → 网络 → 只用 WiFi 联网，并显示当前网络类型（Wi-Fi / 移动数据）
- 开启后，移动数据下：**不播放未缓存的回目、不缓存、不预取、不查更新、不上报日志、
  不搜网络**；已经存到手机里的音频照常播放（完全离线）
- 网络类型由原生 `ConnectivityManager` 提供（新增 `tingshu/network` 通道 +
  `tingshu/network_events` 推变化），不靠"能不能连通"猜
- 判定抽成纯函数 `NetworkGuard.blockedByPolicy`，6 个单测覆盖
  （含"未知类型不误伤""计费 other 也拦"）
- 各入口的提示都写明原因与解决办法，不是笼统的"网络错误"

**签名加固**

- release 签名显式启用 v2 + v3（原只有 v2）；v1 在 minSdk 24 下系统不需要
- **缺少 `key.properties` 时构建直接失败**，不再回退 debug 签名——
  debug 证书的包无法覆盖升级，用户会以为"装不上"
- 新增 `docs/10-安装与签名说明.md`：解释"已签名为什么还提示未知来源"、
  各品牌一次设置路径、以及备案/上架/厂商认证的可行路径与材料清单


### 1.1.32（36）· 11-29 · 修「只用 WiFi 联网」在真机上不生效

**现象**：真机（华为 SGT-AL10，1.1.31）开着开关走移动数据，**没存过的回目照样能播**，
服务端日志里一次 `net.blocked` 都没有；模拟器同一版本能正确拦住。

**根因（三个都会静默放行的口子，叠在一起就是"拦不住"）**

1. **只在启动时问一次系统**。之后全靠 `EventChannel` 推变化，部分机型（华为/荣耀
   省电策略、进程被冻结期间）切网不推事件，缓存的旧值就一直是 `wifi`。
2. **原生侧把 `caps == null` 报成 `none`**。`none`（没网）在策略里是"不拦"，
   而真相是"这次没读到"。
3. **Dart 侧 `unknown` 也是"不拦"**（本意是别误伤启动瞬间，但成了永久漏洞）。

**改法**

- `NetworkGuard` 新增 `ensureFresh()`：真要联网前**重新问一遍**系统（5 秒节流），
  播放前、App 回前台、进设置页、每个 HTTP 请求都会过这一关
- 读不到类型时不等于 WiFi：`resolveKind()` 退回**上次确认过**的类型
  （新增 4 个单测钉住："上次是移动数据就照样拦""上次是 WiFi 就放行""冷启动才 unknown"）
- 原生 `currentNetwork()` 改为返回 `{type, metered, notMetered, vpn}`：
  `caps == null` → `unknown`（不再谎报 `none`）；`metered` 取系统能力位
  `NET_CAPABILITY_NOT_METERED` 与 `isActiveNetworkMetered`/蜂窝传输里更保守的那个
- 新增 `core/network/guard_interceptor.dart`：挂在 bili / 夸克 / 缓存 / 名录 /
  更新 / 日志上报 6 个 Dio 上，**页面忘了判断也漏不出去**。
  只拦"判得准"的情况（明确移动数据/计费网络），判不出类型时不硬拦——
  免得把其实在 WiFi 上的人锁在门外
- **诊断可读**：新增 `net.state` / `net.decision` / `net.probe.fail` 三类日志；
  `play.start` 带上 `cache=yes/no`、`net=类型`、`wifiOnly`——
  下次"没拦住"先看这两项就知道是走了网络还是本地缓存
- 设置 → 网络 → 新增**「网络检测」**入口：点一下现问系统，弹一句"现在：移动数据（计费），
  按设置不联网"，下面小字常显 `类型 mobile · 计费 是 · 开关 开`
  （家属在电话里让老人念这一行即可）

**排查笔记**：这类"开关没用"的问题别只看代码逻辑，先看有没有 `net.blocked` 日志——
没有就说明守卫压根没判成"该拦"，方向直接转向"类型是怎么认出来的"。
另外要排除一种正常情况：那一回**已经在缓存里**，移动数据下播放本地文件是设计如此，
`play.start` 的 `cache=yes` 就是证据。

### 1.1.33（37）· 11-29 · 推荐不再空转 + 预取提到 10 回

**「推荐一本 / 换一本」和"只用 WiFi"打架**

- 现象：移动数据下点"推荐一本"，界面一路"正在找《…》…"转半分钟（名录 6 条全试完，
  再试 7 个演员关键词），最后只给一句"找书时网络不太顺"
- 原因：`pick()` 不管拦不拦都往下走，每条都要搜网 + 取详情，失败就 `continue`
- 改法：
  - 本地书架没得推、必须联网时，**先问一次允不允许联网**；拦着就抛
    `RecommendBlocked`，界面直说"现在是移动数据，已按设置不联网。连上 WiFi 再点推荐"
  - 名录/关键词两条链都加 `_maxFailStreak = 2`：连续两次失败就收手，
    **不再把整个列表遍历一遍**（断网时 3~4 次失败就返回）
  - 搜索/详情里一旦发现已被策略拦住，立刻抛，不做无谓重试
  - 播放页「不喜欢这本，换一本」同样区分"被拦"与"真没找到"，
    被拦时给"连上 WiFi 再换"+"去添加"按钮，不再谎报"网上也没找到别的"
  - 真断网（`offline`）时文案改成"现在没有网络。让家里人看看 WiFi 是不是断了"

**预取从 2 回提到 10 回**

- `ting_player._prefetchNext`：`_prefetchAhead = 10`（原来 2）
- 好处：切下一回不用等；**断开 WiFi 后还有 1~3 小时能听**，
  "换一本"也有更多本地内容可挑
- 分寸：移动数据（用户自己关了"只用 WiFi"）下只预取 **3 回**，
  不替人一次花几百兆
- 缓存总量仍是 10G 上限 + 最久未听先淘汰，不会无限涨

### 1.1.34（38）· 11-29 · 带按钮的提示条永不消失

**现象**：点「不喜欢这本，换一本」（书架只有一本、且按设置不联网）后，
底部那条"现在是移动数据…去添加"一直压在「上一回/下一回」上面，几分钟都不走。

**根因**：Flutter 的 `SnackBar` 默认 `persist = (action != null)`（见
`packages/flutter/lib/src/material/snack_bar.dart`），**只要带操作按钮就不会自动消失**。
1.1.30 起的"换不了：书架里只有这一本"一直有这个问题，只是平时很少走到那条路径。

**改法**：`showTip` 统一显式传 `persist: false`，仍按各自 duration 收掉。
实测：3 秒时还在、19 秒时已消失。

### 1.1.35（39）· 11-29 · 缓存目录自愈 + 复核后转正

- `CacheEngine._downloadFrom` / `_persist`：写入前确认目录存在，不在就重建。
  手机"清理加速"或系统存储回收会删掉 `Android/data/<包>/files` 下的文件夹，
  而进程还活着——原来之后每次写都抛 `PathNotFoundException`，
  **听着正常但缓存永久失效**（这次复核时被我拿 `rm -rf` 删目录复现了同一个现象）
- 复核内容（转正前）：模拟器实录
  - 移动数据 + 开关开 + 未缓存 → 播放页出现"这一回还没存到手机里…"，
    日志 `net.blocked {type: mobile}` ✅
  - WiFi → 判定 `type=wifi, metered=false`，正常播放并开始缓存 ✅
  - 移动数据 + 开关关 → 正常播放，预取只下 3 回（实测 1 当前 + 3 后续）✅
  - 带按钮提示条 19 秒内消失 ✅
  - 108 单测全绿、`flutter analyze` 无 error
- 两条线同版本 39 发布（`--both`），避免 beta 设备被"降级"

### 1.1.37（41）· 11-30 · 修缓存清单回数显示 0

- `CacheEngine.byBook()` 返回的字段是 `count`，而日志详情读的是 `cached`，
  于是每本书都显示「0/100 回」，看着像没缓存（实际有 99 M）。统一成 `cached`。

### 1.1.36（40）· 11-30 · 主界面精简 + 日志进阶 + 远程恢复

四个需求一起做，都是"老人误触 / 家属远程处理"这条线上的：

**1. 主界面只留播放**

- 首页只剩「继续收听」大卡片 + 迷你播放条；书架网格和"推荐一本"格子全部撤掉
- 「推荐一本」移到右上角菜单（第二层），书架本来就在菜单里（全部书架）
- 理由：老人手指一滑就点到书架上，接着就要联网搜书几十秒，看着像卡死；
  推荐一本更是"一点就开始找书"，最容易误触
- 空书架/一本听完时的引导卡片保留（否则新手机没有入口）

**2. 日志能点进去看进阶内容**

- 每条日志可点，进入 `pages/log_detail_page.dart`：
  完整时间、级别、类型、消息、**全部字段（不截断）**、
  **设备版本（含 versionCode）**、机型/厂商/安卓 API、
  **存储占用（缓存/上限）**、缓存回数、书架部数、**缓存清单（按书：几回/多少 M）**
- 数据来源分两种：本机取实时值；远程设备用**那台手机最近一次上报时带过来的体检信息**
- 上报载荷新增 `stats`（`services/device_stats.dart` 汇总），服务器存进 `device.json`，
  `/list` 一并返回；老版本 App 不带这个字段时保留上一次的，不会被冲成空
- 设备列表每行也顺带显示「版本(号) · 条数 · 缓存 356 M · 12 回 · 书架 3 部」

**3. 远程恢复（家属在外把老人拉回原位）**

- 服务器新增（`server/log_server.py`）：
  - `POST /state` 设备心跳（书/回目/第几秒/是否在放），保留最近 60 条历史
  - `GET /state?device=` 家属读时间线
  - `PUT /remote` 家属下发（`resume` 回到某书某回某秒 / `pause` 先停下）
  - `GET /remote?device=` 设备轮询取指令，同时带 `applied` 回执
  - `POST /remote/ack` 设备回报执行结果
- App 新增 `services/remote_service.dart`：**每 10 秒**轮询一次，
  指令 id 比上次大才执行（存 `ts_remote_applied_id`，切前台不会重放同一刀）；
  执行后回执，并记一条 `remote.apply` 日志
- 只对**书架里已有的书**生效：不在书架就回报失败，绝不在老人手机上偷偷联网搜书
- "只用 WiFi" 开着且走移动数据时不轮询（守住流量承诺）
- 家属入口：设置 → 远程（家属用）→ 远程恢复 → 选设备 → 时间线里点「恢复到这儿」，
  或「远程暂停」；页面每 5 秒刷新，能看到"已生效/未生效 + 原因"

**4. 联网判断更即时**

- `NetGuardInterceptor` 每次真联网前都问系统（原来 5 秒节流 → 1 秒）
- 播放前**强制**问一次（不吃任何缓存）：刚关掉 WiFi 就点播放也不会走流量
- 回前台时也重新问一次（后台被冻结期间丢掉的网络事件靠这次补上）

---

## 3. 架构里程碑（谁在哪一版进来）

| 能力 | 引入版本 | 关键文件 |
|---|---|---|
| B 站源（WBI 签名/风控） | 1.0.0 | `services/bili_source.dart`、`core/network/*` |
| 本地缓存（10G、淘汰） | 1.0.0 | `services/cache/cache_engine.dart` |
| 播放核心（media_kit） | 1.0.0 | `player/ting_player.dart` |
| 媒体通知/锁屏 | 1.1.0 | `player/ting_audio_handler.dart`、`main.dart` |
| 自动更新 + 双通道 | 1.1.0 / 1.1.6 | `services/update_service.dart`、`widgets/update_prompt.dart` |
| 首次配置向导 + 权限 | 1.1.1 | `pages/setup_page.dart`、`services/device_perms.dart` |
| 夸克网盘 | 1.1.8 | `services/quark/{quark_api,quark_source}.dart` |
| 推荐 | 1.1.8 → 1.1.29 名录化 | `services/recommend.dart`、`services/recommend_catalog.dart` |
| NAS（WebDAV） | 1.1.21 | `services/nas/{webdav_client,nas_source,scanner}.dart` |
| 搜索 | 1.1.24 | `pages/search_page.dart`、`services/local_search.dart` |
| 播放历史 | 1.1.28 | `services/history.dart`、`pages/history_page.dart` |
| 设备日志 | 1.1.27 | `services/{app_log,log_reporter}.dart`、`pages/log_page.dart` |
| 书架备份 | 1.1.17 | `services/backup_service.dart` + `MainActivity` 通道 |
| 清除全部数据 | 1.1.11 | `services/app_wipe.dart` |

---

## 4. 数据与存储（接手必看）

### 4.1 SharedPreferences 键位

| 键 | 用途 | 读写出入口 |
|---|---|---|
| `ts_shelf` | 书架 + 每本进度（JSON） | `Library`（**唯一写入出口**） |
| `ts_heard` | 听过的书名指纹（推荐去重） | `Library.noteHeard` |
| `ts_setup_done` | 首次配置完成 | `Library` |
| `ts_source` | 当前播放源 `bili/quark/nas` | `Library` |
| `ts_quark_root` / `ts_quark_root_name` | 夸克选的评书目录 | `Library` |
| `ts_sleep_minutes` / `ts_wifi_only` | 旧设置项（UI 已移除定时） | `Library` |
| `ts_restore_declined` | 用户说过"不用恢复" | `Library` |
| `ts_history` | 播放历史（最多 60 本） | `PlayHistory` |
| `ts_shelf_broken` | 书架 JSON 损坏时的原文备份 | `Library.load` |
| `ts_update_url` / `ts_update_channel` / `ts_skip_code` / `ts_auto_update` | 更新设置 | `UpdateService` |
| `ts_nas_url` / `ts_nas_user` / `ts_nas_pass` / `ts_nas_root` / `ts_nas_root_name` | NAS 配置 | `NasSource` |
| `ts_rec_catalog` / `ts_rec_catalog_at` / `ts_rec_catalog_dirty` | 推荐名录缓存与未同步标记 | `RecommendCatalog` |
| `ts_device_id` / `ts_device_id_legacy` / `ts_device_name` | 设备标识与名字 | `AppLog` |
| `ts_log_sent_at` | 日志上报游标 | `LogReporter` |

### 4.2 文件

| 路径 | 内容 |
|---|---|
| `Android/data/<包名>/files/ting_audio/*.audio` + `index.json` | 音频缓存（上限 10G，优淘汰已听完） |
| `Android/data/<包名>/files/ting_audio/*.part` | 边听边存的临时文件 |
| app support `app_logs/YYYY-MM-DD.jsonl` | 设备日志（留 14 天） |
| `Android/media/<包名>/听评书/听评书-备份.json` | 书架备份（主） |
| `Download/听评书/听评书-备份.json` | 书架备份（副，家属可见） |
| 下载目录 `update/` | 更新包（安装后清理） |

### 4.3 服务端

- 更新包：`/opt/tingshu/www/`（`version*.json`、`tingshu*.apk`、`recommend.json`），
  Docker `tingshu-update`（127.0.0.1:8765），主机 nginx `/tingshu/`
- 日志/名录服务：`/opt/tingshu-log/log_server.py`（systemd `tingshu-log`，127.0.0.1:8790），
  数据 `/opt/tingshu-log/data/<deviceId>/`，nginx `/tingshu-log/`
- NAS：frp TCP 隧道 → 服务器 6005 → nginx `/dav/`

**接口（都要 `X-TS-Token`）**

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/report` | 上报日志（带 `legacyIds` 合并旧设备号） |
| GET | `/list` | 设备列表（按最近活跃排序） |
| GET | `/tail?device=&limit=` | 某设备最近 N 条 |
| GET | `/export?device=` | 整台设备纯文本导出 |
| POST | `/rename` | 改设备名 |
| DELETE | `/device?device=` | 删设备日志 |
| GET/PUT | `/catalog` | 读/写推荐名录 |
| GET | `/health` | 存活检查 |

---

## 5. 踩坑索引（按症状查）

| # | 症状 | 真因 | 修法 | 版本 |
|---:|---|---|---|---|
| 1 | 更新判断错乱/装不上 | `--split-per-abi` 把 versionCode 改成 2001 | 只发通用包 | 1.0.0 |
| 2 | 通知栏没内容/锁屏没控件 | 会话建得晚、缺 `AudioServiceWidget` | `runApp` 前 `AudioService.init` | 1.1.0 |
| 3 | 媒体控件闪退（Android 12-） | 折叠通知按钮索引写死 `[0,2,4]` 越界 | 从实际列表现算 | 1.1.10 |
| 4 | 部分 ROM 锁屏不显示控件 | 渠道 `IMPORTANCE_LOW` | 抢先建 DEFAULT 渠道（换新 ID） | 1.1.12 |
| 5 | 清数据后"复活" | SharedPreferences 写回整份内存 | `AppWipe.wiping` + 内存 map clear | 1.1.11 |
| 6 | 清完停在桌面（像闪退） | Android 10+ 禁止后台启动 Activity | 应用内重建 + 跳向导 | 1.1.11 |
| 7 | 更新后变新机（数据没了） | 启动超时 → 空书架写回磁盘 | `_ready` 守卫 + 逐项容错 | 1.1.18 |
| 8 | 夸克能解析不能播 | `/file/download` 的 data 是数组，被当对象强转 | `_requestRaw` + `extractDownloadUrl` | 1.1.20 |
| 9 | NAS 扫描"没有音频文件" | 目录缺尾斜杠被 301；文件名二次解码；作者目录误判为卷 | 三处都修 | 1.1.23 |
| 10 | 推荐推相声 | 按播放量取"评书"结果 | 黑名单 + 名录 | 1.1.8 / 1.1.29 |
| 11 | 字体全变两行 | 只钳 1.25 倍，仍会折行 | `TextScaler.noScaling` | 1.1.29 |
| 12 | 同一台手机多条设备 | 设备号随机、重装就变 | ANDROID_ID + legacyIds 合并 | 1.1.30 |
| 13 | 日志一条都上不去 | 只在启动发一次，进程被杀 | 六触发点 + 从最老批次发 | 1.1.29 |
| 14 | `git push` 连不上 | 代理端口每会话都变 | 不要写死 `http.proxy`，用环境变量 | — |
| 15 | 构建卡在 media_kit | 需从 GitHub 下 libmpv jar | `tools/media_kit_jars/` + `ensure_media_kit_jars.sh` | — |

---

## 6. 接手检查清单

**先读**

1. `docs/00-AI接手须知.md` —— 目录结构、分层规则、禁止事项
2. 本文件 §0 / §4 / §5 —— 当前状态、存储键、已踩的坑
3. `docs/01-工作日志.md` —— 需要细节时按阶段查
4. `docs/05-待办与风险.md` —— 已知限制（卓易通媒体、夸克接口变动等）

**动手前确认**

- 改代码只在 `E:\pingshu\src`（git 仓库）；`E:\pingshu` 下只有 `src`、`安装包`、`签名备份`
- `flutter pub get && flutter analyze && flutter test` 应全绿（97 例）
- 构建前不需要手动放 jar（`publish.sh` 会调 `ensure_media_kit_jars.sh`）
- **没有明确指示不要动标准线**；改动先 `--beta`
- 签名文件在 `src/android/app/tingshu-release.jks`，另有一份 `E:\pingshu\签名备份\`

**验证习惯**

- UI 改动必须截图自己看一眼（"代码对、显示不合格"出过两次）
- 交互验证不要凭一次点击失败下结论：先核对 `uiautomator` 给的真实坐标
- 数据类改动先想清楚"读没读完"和"写回什么"，这是数据丢失的根源

**发版**

```bash
cd E:\pingshu\src
./tools/publish.sh "说明" --beta
# 归档：cp build/app/outputs/flutter-apk/app-release.apk ../安装包/听评书-X.Y.Z-beta.apk
# Release：gh release create vX.Y.Z-beta <ascii-name>.apk --title "..." --prerelease
#   注意上传文件名用 ASCII（中文名会被截断成 -1.1.20.apk）
```

---

## 7. 维护本文件

- 每次发版在 §1 表格加一行，在 §2 追加一节（写"改了什么 / 为什么 / 涉及文件"）
- 修了线上故障，同时更新 §5 的坑表
- 架构/存储/接口有变化，更新 §3 / §4
- 不确定的版本不要编造细节，标注"内部迭代"比写错更有用
