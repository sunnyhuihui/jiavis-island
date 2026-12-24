# jiavis-island

**0.9.2 预览版** · [下载 Mac 通用 DMG](https://github.com/sunnyhuihui/jiavis-island/releases/download/v0.9.2/jiavis-island-0.9.2-universal.dmg) · [完整源码](https://github.com/sunnyhuihui/jiavis-island/releases/download/v0.9.2/jiavis-island-0.9.2-source.zip) · [更新说明与校验值](https://github.com/sunnyhuihui/jiavis-island/releases/tag/v0.9.2)

Mac、iPhone、实时活动与 Apple Watch 使用同一版本号。Mac 预览包尚未公证，[首次打开请看这里](#安装)。手机和随行手表需要 Xcode 签名安装，跨网连接使用自己的中继。

![jiavis-island 贾维斯刘海工作台，展示待确认、进行中、已完成会话和 Codex 剩余额度](docs/images/cover.png)

**macOS 13+ · Apple Silicon 与 Intel · Swift / AppKit / SwiftUI · [MIT](LICENSE)**

在 Mac 屏幕顶部看 Agent 的进度、回答提问，把待用的文件拖进暂存区。全局启动器可按需开启，开启后按 **⌥1** 打开备忘录，再按一次隐藏它。没有刘海的显示器也能用，无需注册。

<p align="center"><img src="docs/images/notch.png" alt="工作中的 Jarvis 和小伙伴，橙色数字表示有一条请求等待处理" width="540"></p>

[安装](#安装) · [访达+](docs/finder-prototype.md) · [iPhone 与 Apple Watch](docs/mobile.md) · [自托管中继](Relay/README.md) · [查看会话](#查看会话) · [审批与回复](#审批与回复) · [暂存与历史](#暂存与历史) · [更换头像](#更换头像) · [快速启动](#快速启动) · [接入指南](docs/integrations.md) · [隐私和卸载](docs/privacy.md)

## 访达+

**设置 → 访达+** 里有总开关、顶部地址栏和右键新建文件三个开关。关闭总开关会停止跟随，分项选择保留。也可以从菜单栏或地址栏右侧的齿轮直接进入。

首次开启时点 **授权小窗**，把小窗里的 Jarvis Island 图标拖到系统「辅助功能」列表，打开对应开关。需要在原窗口切换目录时再允许「自动化 → 访达」。系统权限可以在小窗里刷新。若看不到地址栏，把普通访达窗口从屏幕顶端往下移一点。

地址栏跟随 macOS 的浅色、深色或自动外观。即便把工作台单独设为深色，浅色访达上的地址栏仍会保持浅色。

<p align="center">
  <img src="docs/images/finder/strip-light.png" alt="浅色系统下的访达地址栏" width="690"><br>
  <img src="docs/images/finder/strip-dark.png" alt="深色系统下的访达地址栏" width="690">
</p>

<p align="center"><img src="docs/images/finder/authorization.png" alt="置顶的授权小窗，可拖动应用图标并检查系统权限" width="394"></p>

- **跳转与复制**　点上级目录跳转，右键复制该级路径。点当前目录或空白处输入路径，回车确认，Esc 取消。
- **新建文件**　点地址栏的文件加号，或右键地址栏空白处。支持文本、Markdown、Office 文档、代码和自定义模板。同名文件自动加序号。
- **文件夹空白处右键**　需要嵌入 Finder Sync 扩展的签名构建，并在系统里启用扩展。公开 DMG 和应用 ZIP 使用临时签名，提供地址栏新建入口。

[开关、授权、支持目录和签名构建说明](docs/finder-prototype.md)

## iPhone 与 Apple Watch

离开电脑后，打开 iPhone 看正在跑的任务，读最新回复、预览图片和文件。可以继续已经完成的会话，也可以选择 Codex、WorkBuddy 或 Antigravity 新建任务。Mac 需保持唤醒、在线并运行 Jarvis Island。

<p align="center">
  <img src="docs/images/mobile/phone-dark.png" alt="iPhone 工作台" width="160">
  <img src="docs/images/mobile/conversation.png" alt="实时会话与附件" width="208">
  <img src="docs/images/mobile/watch-tasks.png" alt="随行手表的进行中和历史任务" width="160">
  <img src="docs/images/mobile/watch-approval.png" alt="腕上人工确认一次" width="160">
</p>

- **手机配对**　先准备[自托管中继](Relay/README.md)。在 Mac 的「设置 → iPhone」导入自己的连接资料，核对授权后用自己的手机扫码。默认记住这台设备的权限，随时可以逐项关闭或撤销。
- **抬腕查看任务**　「Jarvis 随行」通过已配对的 iPhone 取得摘要，可切换「进行中」与「历史」，点开查看单项状态。只有仍有效且允许在腕上处理的请求才提供一次允许或拒绝。记住权限不会自动点确认。
- **同步条件**　手机与 Mac 可使用不同网络。手表需要能联系手机，手机需要能访问中继。未配置 APNs 时请抬腕打开或手动刷新，锁屏时无法保证后台即时提醒。

以上均为演示数据。[安装与使用](docs/mobile.md) · [模拟器验收](docs/mobile-acceptance.md) · [早期独立表端](docs/watch.md) · [上架步骤](docs/publishing.md) · [产品路线](docs/roadmap.md)

## 安装

### Mac 直接安装

适用于 macOS 13 及以上的 Apple Silicon 或 Intel Mac。只使用 Mac 版，下载一个 DMG 就够了，无需 Xcode 或 Apple 开发者账号。

1. 从 [v0.9.2 下载页](https://github.com/sunnyhuihui/jiavis-island/releases/tag/v0.9.2) 获取 `jiavis-island-0.9.2-universal.dmg`。下方的 Source code 是源码。
2. 从菜单栏退出旧版。打开 DMG，把 `Jarvis Island.app` 拖到「应用程序」。升级时请替换原位置的副本。旧名 `jiavis-island.app` 的用户也可用下方的 `make install` 迁移，避免两份同时运行。
3. 推出磁盘镜像，从安装目录打开应用。移到屏幕顶部展开工作台，或从菜单栏进入设置。新安装默认关闭全局启动器，可在「设置 → 快速启动」中开启。

**首次打开**　预览包采用临时签名。核实来源与校验值后，可打开 DMG 中的「首次打开.html」直达「隐私与安全性」。若系统允许，按 [Apple 的说明](https://support.apple.com/zh-cn/102445) 对这一个应用选择「仍要打开」。已有用户可在「设置 → 关于与更新」直达同一页面。若提示损坏、恶意软件或受设备管理，请停止安装。

只想打开系统设置也可以在终端执行下面的命令。它不更改系统安全策略。

```sh
open 'x-apple.systempreferences:com.apple.preference.security'
```

如需核对下载完整性，在下载目录运行 `shasum -a 256 jiavis-island-0.9.2-universal.dmg`，与同一版本下载页的 `SHA256SUMS` 比对。校验值不能代替开发者签名或公证。

### 检查更新

**从 0.7.0 或更早版本升级**，请先按上面的步骤手动安装一次。0.7.1 起，Mac 版默认在每次应用启动时检查一次 [GitHub Releases](https://github.com/sunnyhuihui/jiavis-island/releases)，无需 GitHub 账号。已是最新版本或临时离线时不会弹窗。

- **有新版时**，弹窗显示版本号与更新说明，同时自动下载 Mac 通用 DMG。点「稍后」可取消本次操作。下载完成的安装包会缓存，校验通过后可复用。 已包含签名访达扩展的安装会提示使用原团队构建，避免临时签名包覆盖右键菜单。
- **安装新版**，点「打开安装包」，从菜单栏退出旧版，再将应用拖回原位置替换并重新打开。应用不会自行退出或覆盖文件。此流程只更新 Mac 版。
- **手动检查**，从菜单栏点「检查更新…」，或进入「设置 → 关于与更新」。关闭「启动时自动检查更新」后仍可手动检查。网络出错时，可重试或前往发布页。

升级会保留原有的启动器和键位偏好。只想使用刘海的老用户，可在「设置 → 快速启动」关闭「启用全局启动器」，以后启动仍保持关闭。

### 从源码安装

准备好 Xcode 或 Apple Command Line Tools，使用 Swift 5.9 及以上版本和 macOS 14 或更新的 SDK。在终端执行以下命令。

```sh
git clone --branch v0.9.2 https://github.com/sunnyhuihui/jiavis-island.git
cd jiavis-island
make install
```

默认按本机架构安装到 `~/Applications/Jarvis Island.app`，保留偏好、绑定与暂存，拒绝降级。旧版改名后请在「接入 Agent」检查已安装 Hook 的路径。首次从源码启用访达扩展时，准备自己的开发签名并运行 `SIGNING_IDENTITY="Apple Development" make install`。已安装扩展时使用原团队更新。

启动后从屏幕顶部或菜单栏图标打开工作台。启用全局启动器后，若单按修饰键无响应，可用菜单栏的「快速启动」或备用键 **⌥J** 进入。J 已用于直达时备用键改为 **⌃⌥J**。在「设置 → 快速启动」里查看输入监控权限和快捷键占用提示。

## 查看会话

<p>
  <img src="docs/images/activity.png" alt="会话状态、已用时间和套餐剩余额度" width="46%">
  <img src="docs/images/detail.png" alt="查看本轮对话、表格和文件卡片，在底部补充指引" width="46%">
</p>

悬停或单击刘海左侧查看会话，点击图钉固定面板。待确认排在前面，可筛选进行中和待确认的任务。点一行查看提问和回复，默认跟随最新消息。「显示工具」只影响本次打开的会话。点右上角箭头尝试跳回 Codex 线程、唤起 WorkBuddy 或打开项目目录。右键可复制 ID 或定位项目。工作台可以在完成、等待确认和出错时给出刘海提示、声音或系统通知。

- **处理时长**从本轮开始计算。进行中和等待确认按秒刷新，结束后保留用时。缺少起点时显示「至少」或最近更新时间。计时不会触发日志扫描。
- **剩余额度**使用最近有效的 Codex 套餐窗口快照。已用 66% 时显示剩余 34%，进度条同步缩短。低于或等于 25% 时显示黄色，低于或等于 10% 时显示红色。重置时间已过就隐藏旧窗口。
- **上下文 token**可将鼠标悬停在有数据的 Codex 会话上查看，也可右键查看。按该会话的上下文窗口减去最近一次占用估算，和套餐余额分开显示。客户端没有提供套餐剩余 token 总数。

### 查看文件、补充指引或停止

- 对话支持 Markdown、常用 HTML 排版、表格和代码复制。点本地文件卡片可快速查看，右键可添加到暂存区。图片在本机生成缩略图，外部链接需主动打开。
- 在进行中的 Codex 或 WorkBuddy 会话底部输入指引，按 **⌘↩** 或点击发送。草稿按会话保存在内存中。点「停止」只请求中断对应任务。
- Codex 优先使用已加载目标线程的本机 App Server。桌面控制需要 macOS 辅助功能权限，且客户端已打开目标会话并提供可识别的输入框与按钮。显示「复制并前往」或「前往停止」时，需要在客户端完成操作。[查看浅色示例](docs/images/detail-light.png) · [控制条件与排错](docs/integrations.md#补充指引与停止)

## 审批与回复

<p>
  <img src="docs/images/approval.png" alt="先看文件改动，再拒绝或允许一次" width="46%">
  <img src="docs/images/question.png" alt="Claude Code 的单选提问与自定义回答" width="46%">
</p>

在「设置 → 接入 Agent → 客户端 Hook」为 **Codex** 或 **Claude Code** 点「接入」。确认后启用本机回复，原配置会先备份，其他 Hook 保留。Codex 还需要在 `/hooks` 中审阅并信任。已有接入可以直接打开「在刘海确认与回复」。

- **待确认**会优先显示。点「去处理」查看命令、文档路径或代码改动，选择拒绝并填写原因、允许一次，或交回原客户端。
- **Claude Code 提问**支持单选、多选、连续多个问题和自由回答。没有客户端回传通道时仅提供提醒与跳转。
- **以后允许**只对同一项目、路径和内容完全相同的 Claude Code 普通文档读取开放，需再次确认。这条文档规则不会放行命令、写入或删除。

**本次会话托管**默认关闭。在接入审批的 Codex 或 Claude Code 会话上点右键，或点详情页的盾牌，核对项目和会话后开启。托管会自动批准该会话当前和后续的权限请求，**包括执行命令、改写或删除文件**。问题和识别出的身份验证仍需手动处理。只对可信任务开启，点盾牌可停止，退出工作台后失效。

回复默认关闭。主动开启后，单次请求最多等待 85 秒。超时、离线或启用隐私模式时，决定权交回原客户端。详细限制见[接入指南](docs/integrations.md)。

## 暂存与历史

<p>
  <img src="docs/images/shelf.png" alt="暂存区的文档、网页和文件夹" width="46%">
  <img src="docs/images/history.png" alt="可搜索和重新暂存的最近 30 天历史地址" width="46%">
</p>

将文件、文件夹或网页拖到刘海右侧。暂存区最多保留 100 项，支持置顶、普通文件预览、复制、拖出和绑定键位。移除引用不会删除原件，也不会解除已有绑定。

点底部的「历史暂存」按名称、路径或网址查找最近 **30 天** 的引用，点击还原箭头放回暂存区。历史仅保存地址和时间，按地址去重。已失效的本地路径不展示，网页不会被后台访问。可逐项忘记或清空历史。

## 更换头像

<p align="center"><img src="docs/images/appearance.png" alt="外观、头像显示方式、自定义上传与恢复默认" width="550"></p>

进入 **设置 → 外观与图标 → 显示头像**。默认「始终显示」，「仅工作时」会在运行或等待确认时显示，「隐藏」保留状态入口。想把空闲时的面板一起收起，可以另开「空闲时隐藏灵动岛」，之后可从菜单栏打开。

「设置 → 外观与图标」可切换跟随系统、浅色、深色。默认显示 [Jarvis 01](docs/design/README.md) 双人头像，可选单人、按活动量自动切换或优先显示活跃 Agent 图标。工作时眨眼，待确认时轻跳，空闲时闭眼静止。低电量或系统开启「减弱动态效果」时停止动画。

选择 Jarvis、小伙伴或某个 Agent，再点「选择图片…」即可单独换图。支持 PNG、JPEG、HEIC、WebP、GIF 首帧，最大 16 MB。仅在本机保存最长边 256 像素的图像副本，可随时恢复默认。

## 快速启动

**新安装默认关闭。** 只用会话、暂存区或手表提醒，可以一直保持关闭。需要时打开「设置 → 快速启动 → 启用全局启动器」，即时生效。

- 从 0.7.0 等已有快捷键配置的版本升级时保留开启状态。只想用灵动岛的老用户，手动关一次即可。
- 关闭会收起启动器，隐藏刘海和菜单栏里的快速启动入口，并释放唤起键、备用键、Option 直达和窗口总览。关闭期间不会监听启动键，也不会在启动时扫描应用目录。
- 重启后会记住选择。重新开启可继续使用原来的唤起键、应用绑定和两个 Option 选项，无需重新设置。

![47 个实体键位的快速启动器](docs/images/launcher.png)

| 操作 | 效果 |
| --- | --- |
| ⌥ + 已绑定键 | 按下目标键立即直达，无需先打开键盘。默认 **⌥1** 打开备忘录，应用在前台时再按会隐藏它，保留窗口和文档 |
| ⌥ + 数字 1 左侧的键（<code>` ~</code>） | 打开当前应用的窗口总览，按 Esc 返回。无需 Shift |
| 按住 ⌥ Option | 约 180 毫秒显示键盘，保持按住可继续直达。单独松开后键盘保持打开 |
| 轻按并松开 ⌥ Option | 在鼠标所在屏幕打开或收起启动器 |
| 字母、数字、标点 | 打开对应键位的应用、文件、文件夹或网页 |
| 空键或编辑模式下点按键帽 | 在键盘内打开应用选择器，正在运行的应用优先 |
| 空格，再输入关键词 | 搜索本机应用、已绑定目标、暂存项。支持拼音、首字母、应用原名和域名 |
| ↑ ↓ / 回车 / Esc | 选择结果、确认或返回。绑定时按回车只保存绑定 |
| 右键 / 拖动键帽 | 改绑、解除、从暂存区选择，或交换两个位置 |
| 从访达拖到键帽 | 直接绑定应用、文件或文件夹 |

![按下空键后，应用选择器悬浮在键位旁，优先显示运行中的应用](docs/images/picker.png)

点「编辑」可让键盘保持在前。从访达拖入一个或多个应用，第一项绑定到落点，后续项目按键盘顺序填入空位。空位不足会保留原布局。把 3 拖到 4，两个应用就会交换快捷键，拖到空键则移动绑定。

刚开始使用时可以按住 Option 对照键盘，再按 1。熟悉键位后直接按 ⌥1 即可。保持 Option 按下时，松开 1 再按 1 也能切换。文件、文件夹和网页每次都按普通打开处理。

左上角的「应用窗口」会显示前台应用在当前桌面上可见的普通窗口数量。点按它或使用 ⌥ + 反引号，进入 macOS [App Exposé](https://support.apple.com/zh-cn/102650)。最小化窗口、其他空间和最近文稿的显示由系统决定。窗口键已有自定义绑定时，普通按键仍会打开原目标。

两类组合键都可以在「设置 → 快速启动」里关闭。它们无需输入监控，注册成功的组合优先于应用内同名快捷键和特殊字符输入。系统或其他应用保留的键会显示冲突提示。窗口总览使用系统自带的 Mission Control，若系统版本不支持，可尝试 ⌃↓。

在「设置 → 快速启动」点击当前快捷键，就可以录制新键或组合键，也能直接选择 Option、Control、Shift、Command、fn / 🌐。普通单键会影响其他应用的输入，录制时需要确认。系统保留键、媒体专用键或已被其他应用占用的按键可能无法注册。

若需要单按修饰键，请在「系统设置 → 隐私与安全性 → 输入监控」中允许该应用，然后返回工作台点「重新检测」。使用 fn 时，先检查其他启动器有没有占用同一个键，再将系统键盘设置中的「按下 🌐 键时」设为「不执行任何操作」。普通组合键无需输入监控。

## 接入 Agent

在「设置 → 接入 Agent」中管理。默认只读本地会话，Hook 和插件按需安装。所有示意图均由原生界面配合示例数据生成，安装的应用、界面语言与可用额度以本机为准。

| 入口 | 客户端 | 能力 |
| --- | --- | --- |
| 本地会话 | Codex Desktop / CLI | 标题、阶段、计时、额度和会话跳转 |
| 本地会话 | Claude Code | 主会话、独立子任务与工具阶段 |
| 本地会话 | WorkBuddy | 读取本地会话日志和只读 SQLite 元数据，合并最新状态 |
| 本地会话 | Gemini CLI | 本地 JSONL、旧版 JSON 会话的消息和工具状态 |
| 客户端 Hook | Codex、Claude Code | 权限审批，Claude Code 另支持提问与文档读取规则 |
| 客户端 Hook | Gemini CLI、Cursor、CodeBuddy、GitHub Copilot CLI | 按各客户端支持的事件报告提交、工具阶段及结束 |
| 模型接入 | DeepSeek、Hugging Face、Gemini | 导出 Python 适配器，包裹已有 SDK 调用。默认只报状态，可显式传入消息、发起提问 |
| 插件与脚本 | OpenCode V2 / V1 | 按客户端版本安装本地事件插件 |
| 插件与脚本 | 其他工作流 | 内置 `jiavis run / emit / step / ask`，可跟踪命令、报告进度和提问 |

四种本地来源可独立开关和更改目录。列表展示最近 24 小时内的活动，超过 15 分钟未更新的活跃会话降为空闲。已完成表示客户端报告本轮结束，测试和部署结果请回到原工具核对。

模型接入不读取网页对话或账户凭据，需在自己的程序中调用适配器。**持久文档规则和临时托管默认都关闭**。文档规则仅用于 Claude Code 指定项目、指定文档的 `Read` 请求，路径、大小和 SHA-256 等均需匹配。退出界面后已安装的 Hook 仍可运行。详见[接入和故障排查](docs/integrations.md)与[数据、权限和卸载](docs/privacy.md)。

## 开发与验证

应用无第三方 Swift 包依赖。完整测试需 macOS 图形会话、Node.js 和 Python 3。

```sh
make test                         # 核心逻辑、命令行、AppKit、OpenCode 和模型适配器
make build                        # 当前架构的应用，输出到 dist/
UNIVERSAL=1 make build            # 同时构建 arm64 和 x86_64
python3 -B scripts/release_source.py  # 核对各端版本号和构建号
(cd Relay && go test ./... && go vet ./...)  # 自托管中继
make previews                     # 用示例数据生成 Mac 文档图片
make watch-demo                   # 打开独立的 Apple Watch 模拟器体验
make watch-test                   # 验证 Watch UI、通知、同网加密回传和隔离 Hook
make watch-archive                # 构建未签名的设备归档
make release                      # 测试并输出通用应用、DMG、ZIP、源码和校验值
```

- `Sources/IslandCore` 负责增量解析、时间和额度、权限策略、接入配置、文件引用和键位存储。
- `Sources/JiavisIsland` 实现原生面板、全局快捷键、文件拖放、预览、设置和通知。
- `Sources/IslandBridge` 处理 Hook JSON 和脚本事件。
- `Mobile` 包含 iPhone、实时活动和随行版 Watch，`Relay` 提供自托管中继与配置示例。安装包不附送服务地址、连接凭据、签名材料或个人会话。
- `Watch` 是独立的 SwiftUI 手表应用，与 Mac 共用消息结构及传输代码。

欢迎提交最小复现和脱敏事件样例。请勿上传原始会话、配置备份、账号信息或含私人路径的截图。提交前运行 `make test`，发布前参考[验收和发布](docs/release.md)。

交互参考 [Vibe Island](https://vibeisland.app/)、浮引启动器与 [Peeko](https://usepeeko.app/)。Jarvis 01 从同一份可编辑画稿导出，工作台使用原生 Core Animation 驱动分层动画。Agent 图标来自 [Lobe Icons](https://github.com/lobehub/lobe-icons)，见[图标许可](Resources/AgentIcons/LICENSE.txt)。本项目与上述产品及各 Agent 厂商无隶属关系。各产品商标归相应权利人所有。
