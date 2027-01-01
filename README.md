<div align="center">

<img src="assets/icon.svg" width="104" alt="Due 当务 App 图标">

# Due · 当务

**当务之急，趁早做完**

一款把「截止时间」放在第一位的 Material 3 待办清单 App

`Flutter` · `Material 3` · `Android 7.0+` · `v2.0.1`

[下载安装](#-下载安装) · [核心功能](#-核心功能) · [界面预览](#-界面预览) · [技术实现](#-技术实现)

</div>

---

## 📱 应用介绍

**Due · 当务** 只回答一个问题：**现在最该做哪件事？**

打开 App，首页顶部就是今天的完成进度和最近两条待办；往下是完整清单，按截止时间从近到远排列，同一时刻「极其重要」的任务排在最前。不需要分类、不需要标签、不需要项目——想到什么，一行文字回车就记下，默认今天 22:00 截止。

App 全程无需账号、无需联网即可使用：任务保存在手机本地，提醒由系统在截止前 30 分钟推送。中文、越南语两套完整文案可随时切换，亮色 / 深色主题一键切换，都会记住你的选择。

---

## ✨ 核心功能

| 功能 | 说明 |
|---|---|
| ⏰ **截止时间排序** | 按截止时间升序，越近越靠前；同一时刻「极其重要」优先 |
| 🎯 **今日待办聚焦** | 首页顶部固定展示最近 2 条未完成，其余收进「还有 N 条未完成」 |
| ➕ **两种新增方式** | 首页输入框回车即建（默认今天 22:00）；长按「添加」展开高级新增；右下角 **+** 进入完整新增页 |
| 📅 **任意截止时间** | 日期与时间自由选择，列表用「今天 / 明天 / 后天 / 11月20日」表达；早于当前的时间会被拦截并提示 |
| 🔔 **本地提醒** | 截止前 **30 分钟** 推送通知，离线可用；任务完成或删除时自动取消对应提醒 |
| 🌐 **中 / 越双语** | 全 App 文案、日期、星期、日期选择器随语言切换，选择结果本地记忆；首次启动跟随系统语言 |
| 🌗 **亮 / 暗主题** | 右上角一键切换，重启后保持 |
| 🌤 **每日激励语** | 首页插画下方每天一句；中文走网络获取并缓存当天结果，失败或离线自动回退本地语料，越南语使用本地语料 |
| 📊 **完成进度** | 环形进度 + 百分比 + 三张插画随完成度切换，全部完成时展示庆祝卡片 |
| 🗂 **三段筛选** | 全部 / 已完成 / 未完成，切换时列表淡入替换 |
| 💾 **本地存储** | 基于 `shared_preferences` 持久化，杀进程、重启手机后数据不丢 |

---

## 🖼 界面预览

<table align="center">
  <tr>
    <td align="center" width="33%"><img src="screenshots/01-home-zh.png" width="100%" alt="首页"><br><sub><b>首页 · 进度 / 今日待办 / 排序</b></sub></td>
    <td align="center" width="33%"><img src="screenshots/02-add-zh.png" width="100%" alt="新增待办"><br><sub><b>新增待办 · 任意日期与提醒</b></sub></td>
    <td align="center" width="33%"><img src="screenshots/03-detail-zh.png" width="100%" alt="待办详情"><br><sub><b>待办详情 · 状态与删除</b></sub></td>
  </tr>
  <tr>
    <td align="center" width="33%"><img src="screenshots/04-home-dark-zh.png" width="100%" alt="深色模式"><br><sub><b>深色模式</b></sub></td>
    <td align="center" width="33%"><img src="screenshots/05-home-vi.png" width="100%" alt="越南语首页"><br><sub><b>越南语 · 首页</b></sub></td>
    <td align="center" width="33%"><img src="screenshots/06-add-vi.png" width="100%" alt="越南语新增页"><br><sub><b>越南语 · 新增待办</b></sub></td>
  </tr>
</table>

> 以上均为 Flutter 版在 OPPO Find X8（Android 15）真机上的实拍截图。

---

## 📲 下载安装

<div align="center">

<img src="assets/qr-download.png" width="190" alt="扫码下载 APK">

**手机扫码即可下载安装**

或直接打开：[Due-v2.0.1.apk（GitHub Release）](https://github.com/XiYuhang-alex/app_due/releases/latest/download/Due-v2.0.1.apk)

国内网络访问 GitHub 较慢时，可用加速地址：[Due-v2.0.1.apk（加速下载）](https://ghproxy.net/https://github.com/XiYuhang-alex/app_due/releases/latest/download/Due-v2.0.1.apk)

</div>

| 项目 | 说明 |
|---|---|
| 版本 | `v2.0.1`（versionCode 5） |
| 大小 | 约 56 MB（含 arm64 / arm / x64，通用包） |
| 包名 | `com.xiyuhang.due_app` |
| 系统要求 | Android 7.0（API 24）及以上 |
| 签名 | debug keystore（课程演示用，请勿用于正式分发） |

**安装步骤**

1. 手机浏览器 / 微信扫一扫打开下载链接，等待 APK 下载完成；
2. 点击安装，如提示「未知来源应用」请在系统设置中允许当前浏览器安装应用；
3. 首次启动会申请通知权限，允许后才能在截止前 30 分钟收到提醒；
4. 电脑端也可直接 `adb install -r Due-v2.0.1.apk`。

---

## 🛠 技术实现

| 项目 | 选型 |
|---|---|
| 框架 | Flutter 3（Dart 3），单文件 `lib/main.dart` 约 3000 行 |
| 设计规范 | Material 3（`ColorScheme.fromSeed(#6750A4)`、M3 默认圆角与字体层级） |
| 国际化 | 自建 `AppLocalizations` + `AppLocalizationsDelegate`，内置 `zh` / `vi` 两套字典，运行期按 `Locale` 取词 |
| 本地存储 | `shared_preferences`：任务 `due.tasks.v1`、分类 `due.categories.v1`、语言 `due-locale`、主题 `due-theme`、每日激励语缓存 `due-quote-<lang>-<date>` |
| 本地通知 | `flutter_local_notifications` + `timezone`，按截止时间提前 30 分钟精确调度；完成 / 删除 / 取消完成时同步取消或重建 |
| 网络 | `dart:io HttpClient` 请求一言 API（4s 连接 / 5s 响应超时），失败静默回退本地语料，不阻塞界面 |
| 测试 | `flutter_test` 组件测试（首页空列表渲染、详情页删除二次确认）+ `flutter analyze` 零告警 |

**权限说明**（`AndroidManifest.xml`）

| 权限 | 用途 |
|---|---|
| `POST_NOTIFICATIONS` | Android 13+ 发送提醒通知 |
| `SCHEDULE_EXACT_ALARM` / `USE_EXACT_ALARM` | 到点准时提醒，避免被系统延迟 |
| `RECEIVE_BOOT_COMPLETED` | 重启后恢复定时提醒 |
| `INTERNET` | 获取每日激励语（失败不影响使用） |
| `VIBRATE` | 通知震动 |

---

## 🚀 本地运行

```bash
cd due_app
flutter pub get
flutter run                  # 连接手机后调试运行
flutter build apk --release  # 打包 release APK
flutter test                 # 运行组件测试
```

> 若工程位于含中文的路径下，release 构建的 AOT 快照器可能读取失败，可先将 `due_app` 复制到纯英文路径（如 `C:\dev\due_app`）再构建。

---

## 📂 目录结构

```
app_due/
├── due_app/                    # Flutter 工程
│   ├── lib/main.dart           # 全部界面、状态、i18n、通知与存储逻辑
│   ├── test/widget_test.dart   # 组件测试
│   ├── assets/                 # 首页插画
│   └── android/                # Android 工程与权限配置
├── screenshots/                # 真机截图（中文 / 越南语 / 深色）
├── assets/
│   ├── icon.svg                # 应用图标
│   └── qr-download.png         # APK 下载二维码
└── README.md
```

---

## 🗓 版本记录

**v2.0.1** — 期末版本
- 全新安装不再内置示例任务：首次启动为空列表，并显示「还没有待办，点击右下角 + 新增」引导卡片
- 其余功能与 v2.0.0 一致

**v2.0.0**
- 新增中 / 越双语：全量文案、日期、日期选择器、通知内容本地化，支持应用内切换与记忆
- 新增本地提醒：截止前 30 分钟通知，精确闹钟调度，重启后自动恢复
- 新增每日激励语：网络获取 + 当天缓存 + 离线兜底
- 新增亮色 / 暗色主题切换并记忆
- 新增今日待办聚焦区、庆祝卡片、完成进度环形动画、列表增删动画
- 完善截止时间校验（不允许早于当前时间）与快捷新增默认时间（22:00 后顺延至次日）

**v1.3.0**
- 新增任务删除与二次确认，`shared_preferences` 本地持久化
- 修复详情页截止时间在窄屏折行的问题

**v1.2.0**
- 首个 Flutter Android 版本，输出 release APK 与真机截图

**v1.1.0**
- 截止日期支持任意日期，排序改为「截止时间 + 重要度」双权重

---

<div align="center">
<sub>移动开发课程期末作业 · 仅用于学习交流</sub>
</div>
