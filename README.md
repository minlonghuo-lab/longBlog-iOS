# longBlog iOS

面向 longBlog 站点维护者的原生 iOS 客户端：在手机上查看站点状态、回复终端留言、编辑与发布文章、管理 Memos，并维护站点配置。

在 App 内使用 GitHub 登录即可管理文章、说说、终端留言和站点配置。当前应用版本及构建号以 `project.yaml` 为准。

> 本仓库仅包含 iOS 客户端，不包含 longBlog 网站、终端留言后端、Memos 服务、部署流水线或 AI 服务。客户端能否使用某项功能，取决于对应服务与协议是否已经配置。

## 功能

应用有五个主入口，AI 写作助手为文章编辑器内置的辅助功能。

### 仪表盘

- 从站点 RSS 统计已公开发布的文章，并汇总公开说说、终端留言会话和友链。
- 公开说说首次读取快照，后续刷新先核对版本，版本未变化时复用内存中的列表。
- 查看 GitHub 最新提交、线上构建标记和部署状态。
- 查看指定域名的 TLS 证书到期信息；网络失败时显示错误或历史核验状态。

部署结果来自远端标记与提交信息的核对，不代表客户端自带构建或发布服务。

### 终端留言

- 连接 longBlog 终端留言服务，查看会话、消息与未读状态。
- 回复访客留言、浏览和删除归档。右上角的信封可查看访客是否填写邮箱，左上角显示同步状态。
- 近期会话及消息先从本机缓存显示，联网后增量更新。
- 配合本地通知与系统后台刷新机制提示新消息。

这不是通用邮件客户端，也不是任意聊天服务客户端。通知和刷新受授权、系统调度、网络与应用状态限制，不保证实时送达或持续后台运行。

### 文章

- 本地文章列表、阅读、撰写、编辑和预览；支持 Markdown，以及显式声明的 HTML 正文格式。
- 编辑标题、正文、标签和手写摘要，插入格式、链接、表格、任务列表、提示块及附件等内容。
- 本地恢复草稿与正式保存分开处理；是否“有修改”通过实际内容快照比较，不只看是否发生过输入事件。选区、光标或预览切换本身不产生正文修改；改回原文也不会继续标为修改。
- 文章工作区固定使用 App 本机的 `Documents/Posts`。文章以带 frontmatter 的标准 `.md` 保存，按 `草稿/`、`已发布/` 与文章子目录组织，附件随文章管理。
- 登录后先核对 GitHub 分支版本，再按文件摘要下载变更的文章和附件，保留本地草稿、修改及未跟踪文件。远端删除只清理符合条件的干净镜像。首次拉取显示百分比，断网或重启后复用已下载的文件。
- 本地草稿确认后直接删除；已发布文章须先暂存下架并提交。

#### 保存、暂存和提交

1. **保存草稿**：未发布文章先保存到本地；恢复草稿用于防止未提交编辑丢失。
2. **暂存发布 / 下架**：加入待处理列表，再在文章列表审阅并一并提交。
3. **批量提交**：基于固定 GitHub 快照创建 blobs、一个 Git tree 和一个 commit，再以 `force: false` 更新 `main`，不是逐篇覆盖远端文件。
4. **已发布文章保存修改**：编辑器有立即同步线上更新的保存路径，请先确认按钮说明与待提交列表。

更新远端分支前会持久化提交检查点，记录仓库、凭据身份代次、基线与目标提交。遇到超时或结果不明时，恢复流程通过只读查询确认是否已应用；不会因为离线恢复而自动重放发布，也不强推或自动改写远端历史。更换仓库或凭据后，未确认事务需要人工核对。

#### 撤销待提交修改

「撤销」针对确认时冻结的本地暂存选择，不是 GitHub 历史回滚：

- 先只读核验远端基线；本地内容、目录、仓库或远端 blob 已变化时拒绝继续。
- 恢复已跟踪内容前保留备份和恢复日志；未跟踪附件、侧件不作简单清空。
- 从未发布的草稿保留正文和附件，仅取消待发布状态。
- 不发送远端提交、不撤回已经发布的历史提交；中断或失败的撤销需要人工检查，不自动重放。

### Memos / 说说

- 说说页按账号核对普通和归档列表版本。旧版服务仍可使用首条记录检查和手动刷新。标签筛选使用当前列表的本地快照。
- 登录后即可查看绑定账号的时间线与详情，撰写和编辑说说，处理标签、可见性、置顶、归档及附件。
- 首次拉取显示百分比，重启后复用已保存的快照与附件。支持图片、音频和视频预览；图片灯箱右上角可保存、发送和复制。
- 私有缓存按 Memos 实例和已验证的账号隔离。已验证绑定可用于离线读取对应缓存。
- 离线只能读取已缓存内容和保存适用的本地草稿，不代表完整镜像已经下载；不会联网后自动发布离线修改。

管理网关代理绑定 Memos 实例的 REST 接口，包括 `/api/v1/user/me`、`/api/v1/memo`、`/api/v1/tag` 和 `/api/v1/resource/blob`。

### 站点配置

- 管理站点 GitHub 仓库中 `.env` 的 `PUBLIC_*` 配置，按分组维护站点信息与友链。
- 网关保留未修改的行，校验并提交公开配置变更。
- 配置子页支持左滑返回。写入 `.env` 后由站点流水线构建与部署。

### AI 写作辅助

- 生成摘要、润色摘要、润色选中文字或全文、从光标处续写。
- 使用可配置模型的 OpenAI-compatible Chat Completions 接口，接口地址必须是 HTTPS。
- 支持流式结果展示，预览后由用户决定是否应用，不自动替代发布决策。
- AI API Key 保存在设备 Keychain；请求会把相关标题、正文、摘要或选中文字发送给所配置的服务。请自行确认服务商的数据政策，避免提交敏感内容。

## 架构

应用使用 **Swift 6、SwiftUI 和 Objective-C + UIKit 混编**。4.0 起，仪表盘统计卡片、外观和 LJH 专属字体设置使用 SwiftUI 与 Observation。导航、编辑器、列表和媒体交互继续由 UIKit 管理。WebKit 负责离线文章和说说排版、图表预览。Minis 兼容版保留 Objective-C 界面和传输实现。

留言使用 Swift 异步 HTTP、消息与会话模型。同一登录身份、票据和请求上下文中的并发 GET 可共享传输，写入独立执行。两种构建共用账号校验、分页规则与存储格式。4.1 起，文章与说说页面按需预热，系统内存紧张时回收闲置渲染资源。低电量或长时间无新消息时，前台轮询频率会降低。

```mermaid
flowchart TD
    App[LBApp / UIKit 五入口] --> Views[仪表盘 · 收件箱 · 文章 · Memos · 配置]
    Views --> Site[LBSiteData / LBPreferences]
    Views --> Inbox[LBAPI / LBSync]
    Views --> Store[LBMdStore 本地文章与事务]
    Views --> Memo[LBMemosClient / 私有缓存]
    Views --> AI[LBAI]
    Views --> Reader[隔离的离线 WKWebView]
    App --> Auth[GitHub 登录与设备会话]
    Auth --> Gateway[longBlog 管理网关]
    Store --> Gateway
    Site --> Env[LBEnvFile / .env]
    Site --> Public[站点公开镜像与构建标记]
    Env --> Gateway
    Inbox -->|获取短期票据| Gateway
    Inbox -->|凭票据直连| Terminal[终端留言服务]
    Memo --> Gateway
    Gateway --> Git[GitHub App / 内容仓库]
    Gateway --> Memos[绑定的 Memos 实例]
    AI --> Compatible[外部 HTTPS AI 接口]
    Reader --> Assets[随包 Reader 资源 / 受控本地资源]
```

| 模块 | 职责 |
| --- | --- |
| `LBApp.m`、`LBNavigationController.*` | 生命周期、五入口、导航与阅读时的系统栏策略 |
| `LB.h`、`LBSite.m` | 公共接口、偏好设置、Keychain、HTTP、GitHub 访问、站点数据汇总 |
| `LBAPI.m`、`LBSync.m`、`LBInbox.m`、`LBChat.m` | 终端留言协议、会话同步、收件箱与回复 |
| `LBEnv.m`、`LBConfig.m`、`LBSettings.m` | dotenv 解析/编辑、站点配置、客户端连接设置 |
| `LBMdStore.*`、`LBPostEditor.*` | 本地文章、同步基线、暂存、提交/恢复和编辑草稿 |
| `LBPostReader.*`、`LBMarkdown.*`、`LBDiagramPreview.*` | 阅读渲染、Markdown 与图表预览 |
| `LBMemosClient.m`、`LBMemosDiskCache.*`、`LBMemos*.m` | Memos 认证、CRUD、时间线、详情、编辑与离线缓存 |
| `LBMemoMedia.*`、`LBAudioCenter.*` | 附件处理、预览与音频播放 |
| `LBAI.*` | AI 请求、流式响应和结果应用界面 |

阅读器使用随包 HTML/CSS/JS、内容安全策略、隔离的脚本世界和受控资源加载。WebView 不直接导航到任意网络页面、文件或子框架；外链与媒体交互由原生侧处理。离线指渲染资源和已有缓存可本地使用，不代表所有外链或远程附件都可离线打开。

## 仓库结构

独立仓库以当前 iOS 客户端目录为根，核心结构如下：

```text
.
├── src/                 # Objective-C 源码、头文件及 Swift/ 界面与留言模块
├── resources/           # 图标与离线阅读器资源
│   └── Reader/          # HTML、CSS、JS 与第三方渲染资源
├── tools/               # 本地构建、资源整理和文章迁移工具
├── tests/               # 源码契约、算法/边界 fixture 与 DOM 测试
├── docs/                # 历史版本排查与审计报告
├── package.json         # 测试与离线 DOM 环境声明
└── project.yaml         # 声明式构建配置
```

使用命令行构建，无需 `.xcodeproj` / `.xcworkspace`。`build/` 是本地产物，不作为源码依赖或提交内容。历史审计位于 `docs/history/`，用于版本追溯与技术记录。

## 配置与首次使用

打开 App，点仪表盘右上角的个人设置，再点「使用 GitHub 统一登录」，在系统浏览器完成授权。管理网关会加载该 GitHub 账号绑定的内容仓库、Memos 实例和终端留言服务。登录前五个板块只显示导航、账户入口和登录提示，本地草稿和缓存随账号解锁。换机后使用同一个账号登录即可重新获得线上管理权限。

| 配置 | 用途与要求 |
| --- | --- |
| 站点 URL | 读取公开文章 RSS、公开说说镜像和线上构建信息；需符合 longBlog 的数据契约 |
| 本地文章目录 | 固定使用本机 `Documents/Posts`。此前选用的外部工作区会复制到本机，保留原文件 |
| AI HTTPS Base URL、模型、API Key | 可选；服务必须实现客户端所需的 Chat Completions 契约 |
| 证书监控域名 | 仅填写域名，不填写协议、端口或 URL 路径 |

管理网关通过 GitHub App 访问绑定的内容仓库。文章路径包括 `content/posts/` 和 `public/assets/`，站点配置位于 `.env`。

终端留言服务需要实现 `/owner/sessions`、`/owner/messages`、`/owner/reply` 及归档/联系信息等接口。公开说说镜像使用站点下的 `/api/shuoshuo-feed/snapshot.json` 和 `/api/shuoshuo-feed/version.json`。仅部署一个普通静态站点或填写任意 API URL，并不能自动获得这些功能。

设备会话与可选的 AI Key 保存在设备 Keychain。可在「已登录设备」中单独撤销设备，在「关于 longBlog」查看版本及项目链接。自行部署时可以在设置中指定已配置好的 HTTPS 管理网关。

### 应用标识与本地数据

当前 IPA 的 Bundle ID 为 `longBlog`。使用这个标识重签安装时，iOS 会为它建立独立的应用数据空间，可以与标识为 `com.huowenlong.longblog.inbox` 的旧版并存。

新版需要重新登录 GitHub。旧版的本机文章、未同步草稿与钥匙串凭据留在旧应用中。GitHub 登录回调沿用管理网关已登记的 URL Scheme，并由发起登录的应用会话接收。

## 构建与安装

### Xcode 混编版（3.5 起）

推荐使用带 iOS 27.2 设备 SDK 的 Xcode 27.2，也可使用带 iOS 26 SDK 的完整 Xcode、Python 3 和 PyYAML，在仓库根目录执行：

```sh
python3 tools/build_xcode.py
```

脚本用 `xcrun --sdk iphoneos --show-sdk-path` 选择当前 Xcode 的设备 SDK，也接受显式 `IOS_SDK`。只会使用已安装的 SDK。最低系统保持 iOS 26.0。Swift 生成 `LongBlogCore-Swift.h`，clang 通过 `LB_SWIFT_CORE=1` 编译调用方并排除重复实现，最后由 swiftc 链接。输出为临时签名的 `build/xcode/longBlog.ipa`，安装前仍需对应设备的有效签名。与 Minis 共用 `project.yaml` 中的版本、应用标识、资源和 Info.plist 配置。

运行 `python3 tools/build_xcode.py --objc-only` 可用 Apple clang 验证纯 Objective-C 代码路径，输出在 `build/xcode/objc/`。这项检查不包含 Minis 自身的链接器。CI 会打印实际 SDK，并保留混编 IPA 构建产物 7 天。

### Minis 兼容版（Objective-C）

- App 包与 IPA 文件的名称使用 `longBlog`。
- 目标最低版本：**iOS 26.0**，arm64。
- Minis 自动选择 `~/.ios-sdk/` 下版本号最高且包含 UIKit、libSystem 的数字版本 iPhoneOS SDK。可用 `IOS_SDK` 指定路径。直接调用外部 mk.py 会使用 `project.yaml` 的 27.2 路径，只有 26.5 时请使用 build_local.py。
- 原生编译器为 clang，链接/打包依赖外部 **Minis ios-dev buildkit**；需要 Python 3、PyYAML、相应工具链和 Apple SDK。
- `ios-dev` 工具链、SDK、签名证书、描述文件及配对材料**不随本仓库分发**。请先按工具链文档完成安装与自检。

在仓库根目录运行：

```sh
# 使用默认外部 buildkit 路径
python3 tools/build_local.py

# 或明确指定已安装的 buildkit
python3 tools/build_local.py /path/to/ios-dev/scripts/mk.py
```

脚本读取 `project.yaml`，以 ARC 编译 Objective-C 源文件；先串行编译、检查非空对象并有限重试，再调用外部 `mk.py` 链接和打包，以规避 iSH 并行编译产生空对象的问题。当前启用 `-Wall -Wextra -Werror`。

**打包成功不等于可以安装。** 基线配置 `sign.mode: adhoc` 不包含开发或分发安装所需的完整授权。安装到设备仍需匹配的签名证书、描述文件和设备条件；请使用外部工具链的签名/安装流程。不要上传 `.p12`、私钥、描述文件、配对文件、Token 或真实私有缓存。

## 测试与验收

```sh
python3 -m unittest discover -s tests -p 'test_swift_terminal.py'
python3 -m unittest discover -s tests -p 'test_sdk_selection.py'
python3 -m unittest discover -s tests -p 'test_dashboard_performance.py'
python3 -m unittest discover -s tests -p 'test_swift_settings.py'
python3 -m unittest discover -s tests -p 'test_polling41.py'
python3 -m unittest discover -s tests -p 'test_reader_resources41.py'
```

### 在 Mac 上运行模拟器

Apple 芯片 Mac 需要完整 Xcode、iPhone 17 设备类型和 iOS 26 或更新的模拟器运行时。首次运行请在仓库根目录准备 Python 环境。

```sh
python3 -m venv build/venv
build/venv/bin/python -m pip install PyYAML==6.0.3
bash tools/run_simulator.sh
```

之后重复执行 `bash tools/run_simulator.sh` 即可。脚本用 `--simulator` 编译 `com.longblog.localdev`，将设备标识保存在 `build/xcode/interactive/udid`，在同一设备上覆盖安装。若 Device Hub 打开的是其他设备，请在侧栏选择 **longBlogDev**。如已手动删除该设备，移走对应的 udid 文件后再运行。独立包名仅隔离本机数据，登录后仍会连接实际服务。

以下命令检查首次启动、五个未登录标签、三个 SwiftUI 组件和离线会话切换。测试会创建、使用并删除一个全新的模拟器，示例数据来自本地。只在模拟器测试版中编译 `tests/SimulatorSmoke.m`。

```sh
python3 tools/build_xcode.py --simulator-smoke
bash tests/run_simulator.sh
```

Swift 测试需要 Swift 6，使用本地 URLProtocol，无需真实凭据。SDK 选择测试使用临时模拟工具。两者均不能替代 iOS 构建。性能采集与对照见 [Performance.md](docs/Performance.md)。

`tests/` 包含 Python 源码契约测试、host-C / Objective-C 边界 fixture 和 Node/DOM 渲染测试。部分测试依赖 SDK、编译器或额外 DOM 环境，按测试文件及 `tests/READER-INTEGRATION.md` 等说明准备环境。

这些测试不是完整的真机端到端验证。历史 2.15.2 审计明确记录了既有基线失败/错误，**不能宣称全套全绿**。

发布前建议至少覆盖：

- 签名安装/覆盖安装、冷启动与升级后的 Keychain 和目录授权。
- 无修改退出、改回原文、输入法组合文本、Undo/Redo、恢复草稿与附件保存。
- 暂存审阅、批量提交、超时后只读确认、远端并发修改、账号/仓库切换。
- 撤销前备份、远端变化时拒绝、草稿与未跟踪附件保留。
- Memos 旧协议兼容性、身份切换、离线私有缓存边界与附件播放。
- 长文/长说说排版、原生正文到格式化阅读的交接、键盘及系统导航栏交互。
- 通知授权、后台调度受限与网络中断时的真实行为。

## 已知限制

- 当前只声明 iOS 26+；更早系统不在支持范围。
- 面向 longBlog 站点的数据布局与后端契约，不是通用 CMS、Git 客户端或任意 Memos 版本适配层。
- 文章保存、发布、站点配置提交会产生真实远端写入，请先用测试仓库和测试内容验收。
- 离线支持不等于自动同步队列，更不等于自动发布。存在未确认提交或撤销日志时，需要核对实际状态。
- 不承诺常驻后台、实时消息推送、固定刷新间隔、所有媒体格式可用或线上部署必然成功。
- 外部 API、GitHub、AI 服务、签名与构建工具变化均可能影响使用；AI 费用由所配置服务决定。

## 来源、许可与第三方资源

本项目由 longBlog 仓库中的 `ios/LongBlogInbox` 独立而来，代码基线为 `a7b1a06` / `2.15.2`。

独立仓库由站点维护者保留权利；阅读器内第三方资源保留其原有声明与许可约束：
- **KaTeX 0.19.0**：MIT 许可证，见 `resources/Reader/vendor/KaTeX-LICENSE.txt`
- **Marked 12.0.2**：MIT 许可证，见 `resources/Reader/vendor/Marked-LICENSE.md`
- **highlight.js 11.12.0**：BSD-3-Clause 许可证，见 `resources/Reader/vendor/Highlight-LICENSE.txt`
- **Mermaid 12.2.0**：MIT / 复合开源许可证，见 `resources/Reader/vendor/Mermaid-LICENSE.txt` 及 `Mermaid-THIRD-PARTY-NOTICES.txt`
- **LXGW WenKai Screen / EB Garamond / JetBrains Mono 字体**：OFL 1.1 / MIT，见各字体目录内声明及 `SiteFonts-PROVENANCE.json`
- **Boxicons**：MIT 许可证，见 `resources/Reader/vendor/Boxicons-LICENSE.txt`

## iCloud Drive 草稿同步

先在 iCloud Drive 创建一个专用文件夹，例如「longBlog 草稿」。在 iPhone 和 Mac 分别进入「个人设置 → iCloud 同步 → 选择文件夹」，从系统选择器选择同一个文件夹，并让两端使用同一个博客仓库。App 会记住各设备的文件夹授权。更换设备或授权失效时，重新选择原来的文件夹即可。

已保存的文章草稿和附件首先写入本机工作区，然后才将副本同步到文件夹。双端同时编辑时保留冲突副本。未点保存的编辑恢复记录保存在本机。打开 App 会补同步，iOS 的后台运行由系统安排。若只需暂时停止同步，可在设置中关掉「同步文章草稿」。

文件夹由用户通过系统选择器授权，现有安装签名流程即可使用，无需注册专用 iCloud 容器或开通 Apple 开发者会员。
