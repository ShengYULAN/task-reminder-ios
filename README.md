# 任务 · iOS 原生版

把 AI 任务管理应用「任务清单」（<https://tasks.suixietai.dpdns.org>）装进 iPhone 的 iOS 原生壳：

- **原生 App 外壳**：SwiftUI + WKWebView，全屏加载任务清单网页（清单 / 今天 / 日历 / AI 助理 / 设置全部功能直接可用）
- **本地通知提醒**：启动后自动向服务器同步任务，按「提前提醒 / 到点提醒 / 重复提醒」排进 iOS 本地通知；锁屏、App 被划掉后也会响
- **每日早间汇总**：按服务端设置里的每日汇总时间（`summaryTime`，开启状态为 `summaryEnabled`）本地定时提醒
- **主屏幕小组件**：WidgetKit 提供「一周任务」小组件，默认显示今天起 7 天的任务（日期、标题、截止或提醒时间、完成状态，未完成的按时间排序，已完成置底，逾期置顶标红，离线时显示上次缓存），点左上角的时间标题（如「一周 ⌄」）会在小组件里展开「今天 / 三天 / 一周 / 30天」选项，点一下立刻切换；支持小/中/大三种尺寸，点时间标题以外的地方打开 App 的「未完成」页；不再提供不能切换时间的独立「今日任务」小组件
- **锁屏快速新建**：锁屏小组件新增「快速新建任务」，同时支持圆形 `+` 和矩形「新建任务」两种样式；点一下通过 `taskreminder://quick-add` 打开 App 的原生快速输入页，不等网页加载，输入框自动弹出键盘；输入一句「明天下午三点交周报」按发送，沿用现有 AI 解析创建任务，随后自动回到清单并刷新网页列表、小组件和本地提醒
- **原生交互细节**：下拉刷新、断网重试页、网页 `alert/confirm` 转原生弹窗、点通知跳到对应任务或「今天」标签页、后台 App Refresh 定期同步
- **启动更快**：原生壳开启 App-Bound Domains，让 WKWebView 也能使用 `sw.js` 的缓存优先策略（页面外壳秒开），同时原生 JS 桥缓存上次成功拉到的任务 / 设置并在页面解析阶段先用缓存画出计数，随后在后台向服务器核对最新数据并无感替换，避免杀后台重进时先看到「0 / 0 / 0 + 加载中…」
- **图标**：沿用任务清单的蓝色打勾图标
- **App 名称**：任务
- **Bundle ID**：`com.shengyulan.taskreminder`（小组件：`com.shengyulan.taskreminder.widget`）
- **最低系统**：iOS 17.0

## 为什么不用远程推送（APNs）

用免费 Apple ID 签名（Sideloadly / SideStore）没有 Push Notifications 权限，不能使用 APNs 远程推送。所以原生壳改用 **本地通知**：

- App 每次启动、回前台、网页里增删改任务、以及系统后台刷新时，都会从 `/api/tasks` 拉一遍任务并重排本地通知；
- 已经在 App 里同步过的任务，到点本地通知会照常响，即使 App 被划掉；
- 在电脑网页上新增、而手机 App 一直没打开过的任务，要等下次打开 App（或后台刷新）才会排上本地提醒；
- 原来 iPhone 主屏幕上的 PWA 如果还留着并开着 Web Push，会收到远程推送；换成原生 App 后建议删掉旧 PWA 图标，避免重复提醒。

如果以后有付费 Apple 开发者账号（$99/年），可以再加 APNs 远程推送（需要 APNs Key + 服务器端改造）。

## 构建方式（免费）

仓库每次推送到 `main` 都会通过 GitHub Actions 的 macOS 构建机编译未签名 IPA，产物：

```text
TaskReminder-unsigned-ipa → TaskReminder-unsigned.ipa
```

构建步骤见 `.github/workflows/build-ipa.yml`：自动下载现有 512 图标并用 `sips` 生成 1024 图标，再 `xcodebuild`（`CODE_SIGNING_ALLOWED=NO`）打包。

## 安装到 iPhone

1. 在 R9000P 上用 **Sideloadly** 登录免费 Apple ID（已配置好），选择 `TaskReminder-unsigned.ipa`，连接 iPhone 后点 Start；
2. 或者把 IPA 导入 **SideStore** 安装；
3. 首次打开 App 时允许通知权限；
4. 如果之前在 Safari 把网页「添加到主屏幕」当 PWA 用，安装原生版后可以删掉原来那个主屏幕图标。
5. 安装后长按主屏幕空白处 → 左上角「编辑」/「＋」→ 搜索「任务」→ 选择「一周任务」→ 选小/中/大尺寸添加到桌面。
6. 锁屏快速新建：长按锁屏空白处 → 自定 → 添加小组件 → 搜索「任务」→ 选择「快速新建任务」→ 选圆形或矩形样式；之后在锁屏点一下即可直接进入输入框。

### 锁屏快速新建说明

- 锁屏小组件本身不请求网络，只作为入口，点一下通过 `taskreminder://quick-add` 打开 App 内的原生 `QuickAddView`；
- 输入页不依赖网页先加载完，App 一打开就弹出输入框和键盘；按键盘「发送」或点「添加任务」后，直接调用现有的 `POST /api/ai/ingest`，由 AI 拆出标题、截止时间和提醒；
- 创建成功后自动关闭输入页回到清单，并立刻刷新网页任务列表、主屏幕小组件和本地通知；如果 AI 只给了追问或没识别出任务，会留在输入页显示原因，方便修改后重试；
- 支持的锁屏样式：圆形 `+`（`accessoryCircular`）和矩形「新建任务」（`accessoryRectangular`）。

### 小组件说明

- 小组件直接请求 `https://tasks.suixietai.dpdns.org/api/tasks` 和 `/api/settings`，时区按设置里的 `timezoneOffsetMinutes` 计算本地日界；
- 小组件按「一周任务」的规则筛选：昨天及更早的逾期未完成任务置顶（标红「逾期」），然后按计划时间列出窗口内未完成任务，已完成置底打勾加删除线；
- 「一周任务」的时间范围可在桌面直接切换：点左上角的时间标题（如「一周 ⌄」）会在标题下方展开「今天 / 三天 / 一周 / 30天」四个选项，点其中一个立刻切换并收起；「今天」只看今天（加逾期），「三天」看今天起 3 天，「一周」看今天起 7 天，「30天」看今天起 30 天；选择会记在小组件自己的 `UserDefaults` 里（键 `tm.widget.week.rangeDays`），下次刷新继续保持；这是用 WidgetKit 的 App Intent 按钮在小组件内部展开选项行模拟的下拉菜单（iOS 主屏幕小组件不支持系统级弹出菜单）；
- 展开选项、切换时间范围这类不涉及数据变化的操作会先用本地缓存立即重绘，不等联网请求，随后再按时间线刷新补拉最新数据；
- 拉取成功后会缓存到小组件自己的 `UserDefaults`，断网时显示上次数据和红色小图标「!」；成功时约每 30 分钟刷新一次，并会在任务提醒/截止时间点、零点自动切换到新的一条时间线；
- App 里增删改任务、回到前台、网页加载完成时会主动让小组件立即刷新；
- 点时间标题只展开时间选项、不打开 App，点小组件其他地方通过 `taskreminder://week` 打开「未完成」标签页；
- 小组件打包在 `TaskWidget.appex` 里，更新安装不会额外占用新的 App ID。

> 用免费 Apple ID + Sideloadly 安装带扩展的 App 时，请确认 Advanced Options 里没有勾选「Remove App PlugIns」；Sideloadly v0.80 支持带 PlugIns 的 IPA。

免费 Apple ID 的签名 7 天过期，过期前用 Sideloadly 重新签一次同一个 IPA 即可覆盖安装（数据保留）。

## 工程结构

```text
TaskApp/
  TaskApp.swift             SwiftUI 入口 + AppDelegate（通知代理、后台刷新）
  WebView.swift             WKWebView 壳、下拉刷新、原生弹窗、JS 桥、断网重试页、锁屏快捷入口调度
  QuickAddView.swift        锁屏快速新建的原生输入页（自动聚焦 + 调用 AI 创建任务）
  NotificationManager.swift 拉取任务并排本地通知（提前/到点/重复/每日汇总）
  Info.plist
  Assets.xcassets/          AppIcon 与启动背景色
TaskWidget/
  TaskWidget.swift          WidgetKit 小组件（主屏幕「一周任务」+ 锁屏「快速新建任务」）
  Info.plist
TaskApp.xcodeproj/          Xcode 工程
.github/workflows/build-ipa.yml  macOS 构建 + 打包未签名 IPA
```