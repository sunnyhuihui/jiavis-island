# Jarvis 随身工作台

**0.9.2（16）· 预览版**　[复验步骤](mobile-acceptance.md) · [中继运维](../Relay/README.md) · [Xcode 工程](../Mobile/JarvisMobile.xcodeproj)

Mac 运行 Agent，iPhone 带走进度和待办，Apple Watch 负责快速决定。Mac 和手机各自能访问中继即可。手表通过已配对的 iPhone 联系 Mac，无需在手表填写服务器地址，也不用手动连接公司 Wi-Fi。

<p>
  <img src="images/mobile/duo.png" height="350" alt="iPhone Duo 浅色工作台，右侧排列会话、提醒、Mac、设置">
  <img src="images/mobile/phone-dark.png" height="350" alt="iPhone 深色工作台，显示实时任务与剩余额度">
  <img src="images/mobile/watch-approval.png" height="226" alt="Apple Watch 随行核对一次性只读操作">
</p>

图中均为模拟器的演示任务或专用测试卡片，未使用真实对话。另见 [Duo 切到其他应用时的灵动岛原图](images/mobile/island-duo.png)。右侧的橙色手掌与数字代表待确认数量。

## 先试一次

1. 在 iPhone 打开 **Jarvis → 先体验一下**。此时点开「提醒」，会看到一条示例请求。
2. 抬腕打开 **Jarvis 随行**，轻点「刷新」。第一次测试让手机保持解锁，Jarvis 留在前台。手表显示「体验中」后可以试「允许一次 → 确认允许」或「拒绝」。回到手机看结果。体验模式不会操作 Mac。
3. 手机进 **设置 → 结束体验**。手表会沿用已授予的通知权限，并保留你手动关闭「随行提醒」的选择。系统尚未授权时可在手表上按需开启。

手表使用 iPhone 内置的 **Jarvis 随行**，无需安装旧的独立版。

## 抬腕查看任务

<p><img src="images/mobile/watch-tasks.png" width="180" alt="进行中与历史任务列表">　<img src="images/mobile/watch-approval.png" width="180" alt="可在手表上核对的审批示例"></p>

点「进行中」查看工作或等你处理的任务，点「历史」回看最近完成和结束的任务，点某一行看详情。没有活跃任务时默认展示历史。手表显示的是手机上最近的任务摘要，最多 30 条，不会同步聊天全文或文件。

抬腕打开后会主动请求更新，右上角也能立即刷新。前台有任务时约每 5 秒请求一次，空闲时约每 15 秒。手机在任务状态变化时会发送最新摘要，手表暂不可达时只保留最新快照。实际到达时间由设备连接与系统调度决定。若数据过期，请先回手机确认连接，再重新核对审批。

## 连接自己的 Mac

已经配对的用户可以直接跳到[打开会话和发起任务](#打开会话和发起任务)。

1. 打开 **Jarvis Island**，在 **设置 → 关于与更新** 核对版本。推荐三端都使用 0.9.2（16）。
2. 在 **设置 → iPhone** 看是否显示「中继已就绪」。没有预配时，先按[中继说明](../Relay/README.md)在受信任的 Mac 准备独立的连接资料。若已连接独立手表，先在「Apple Watch」页断开。隐私模式会阻止配对。
3. 新配对默认选中「记住配对与权限」和「开启全部可用的工作台权限」。请先核对说明。只想看匿名任务状态可取消第二项，稍后再逐项开启。处理审批还需要在对应 Agent 启用接入。
4. 点击 **同意并生成配对码** 或 **生成配对码**，用手机 Jarvis 的「扫描配对码」扫描。二维码两分钟有效，仅可使用一次，含本次配对密钥，请勿截图发给别人。相机不可用时，在手机「连接帮助」里可粘贴本次配对资料。扫码优先。
5. 手机点 **Mac → 测试连接**，看到「Mac 已回应」后，在 Mac 点击「发送测试提醒」。手表打开随行版刷新。无需执行真实命令即可验证消息到达。

原配对和授权会随同签名升级恢复。遇到系统钥匙串询问时，由本人确认。错过后可点「恢复原配对」。换机、解除配对或丢失配对密钥需要重新连接。Mac 关机、休眠或断网时无法执行任务。

## 打开会话和发起任务

1. **在 Mac 管理权限**。在「设置 → iPhone」逐项调整。旧设备已配对、尚未保存过授权时，可点「全部授权并记住…」并核对本机弹窗。授权允许远程查看对话和按需预览附件、发起和继续任务、发指引或停止、手动处理允许的审批及使用快捷方式。Agent 可能修改文件并消耗额度。审批仍需逐项手动处理，已关闭的权限不会因重启再次打开。
2. **在 iPhone 新建**。点工作台右上角的写字按钮，选择 Agent 和工作目录，输入指令，核对后点「确认发送」。默认目录为 Mac 的 `~/Documents/Jarvis Tasks`，也可选择 Mac 提供的最近项目。请先在电脑上安装并登录对应客户端。真实任务会消耗账号额度，可能修改文件。
3. **看输出与文件**。点进会话就会跟随回复，往上读时可暂停跟随，点「回到最新」继续。点附件卡片按需查看图片、分页面的 PDF、文本或代码。手机仅获得缩略图、页面或文本预览，不持有电脑的文件访问权。仅支持会话里明确引用、通过路径检查的项目文件与受支持的客户端上传项。图片和 PDF 上限 16 MiB，文本上限 512 KiB。可执行文件、路径越界、已移动或其他不支持的格式请回 Mac 查阅。
4. **完成后继续**。支持原会话续跑时，在底部直接追加要求，或点「编辑上次指令」修改后再发送。已发送的历史不会被覆盖。无法确认原线程和项目时，可点「用这条指令新建任务」重新选择 Agent 和目录。新任务只带入文字，不会复制历史和附件。

<p>
  <img src="images/mobile/new-task.png" height="300" alt="在 iPhone Duo 选择 Agent 和工作目录">
  <img src="images/mobile/conversation.png" height="300" alt="实时会话和图片、文本文件卡片">
  <img src="images/mobile/continue.png" height="300" alt="完成任务后编辑上一条指令继续">
</p>

以上为 iPhone Duo 模拟器中的测试任务。由手机发起的任务在 Mac 和手机上逐步显示公开回复。客户端自行启动的任务按公开记录写入节奏更新，部分客户端会在整段写完后才提供内容。手机退出详情后停止请求该会话，连接中断后订阅自动到期。

### 客户端接入

| Mac 客户端 | 手机发起与续跑 | 会话来源 |
| --- | --- | --- |
| Codex | 新建、继续可恢复的原线程，支持运行中指引 | Codex 本地会话与应用内的 App Server |
| WorkBuddy | 新建、继续可恢复的原会话 | WorkBuddy 客户端内置命令行、会话日志与元数据 |
| Antigravity（反重力） | 用 agy 新建和续跑。App、IDE 的历史可另开任务 | App、IDE 和 agy 分开读取，保留各自的项目目录 |
| Gemini CLI | 查看已公开的对话和状态 | 与 Antigravity 分开识别，使用独立的聊天记录 |

在 Mac **设置 → 接入 Agent → 本地会话** 检查开关和目录。要让客户端及时报告状态，在 **客户端 Hook** 中分别为 WorkBuddy 和 Antigravity 点「接入」，按提示重启对应客户端。两个 Hook 只上报状态，不代替审批。原先的 CodeBuddy 或 Gemini CLI 配置不会自动覆盖这两个客户端。

## 手机上的四个入口

| 入口 | 能做什么 | 限制 |
| --- | --- | --- |
| 会话 | 看状态、耗时和剩余额度，跟随回复、预览附件、继续或新建任务 | 按页读取最近的公开问答，不转发原始工具输出。指引与停止需要客户端支持，目标轮次改变会拒绝执行 |
| 提醒 | 看完成、失败、等待确认，允许一次或拒绝 | 对照 Mac 上仍有效的请求。密码、系统授权和未通过安全检查的操作回到 Mac 处理 |
| Mac | 测试连接，打开 Mac 上预先绑定的应用、网页，在访达中定位暂存引用 | 需单独授权。启动器关闭时仍可查看已授权的暂存引用。手机不能提交任意路径、网址或终端命令 |
| 设置 | 切换灵动岛、查看手表联通状态、管理通知和撤销配对 | 关闭实时活动后立即移除系统卡片，仍可在 App 内看状态 |

**灵动岛与通知**　有工作中的任务或待处理请求时，指示器只显示汇总数量和计时。系统按机型、屏幕形态和活动状态决定位置。数据过期后会提示打开刷新。当前个人开发签名未启用 Apple 推送，前台可以同步，手表打开时可以向手机请求更新。手机被强制退出时请先重新打开。不要依赖本版在手机锁屏后持续唤醒或提醒。参见 Apple 的[实时活动说明](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)、[设备通信](https://developer.apple.com/documentation/watchconnectivity/wcsession)与[手表通知转发](https://developer.apple.com/documentation/watchos-apps/taking-advantage-of-notification-forwarding)。

## 安装与续签

需完整 Xcode、对应 SDK、Apple 开发签名、已信任的 iPhone 和已配对的手表。当前目标最低为 iOS 17 与 watchOS 10。手机包已经包含手表和实时活动组件。个人开发签名只适用于配置中列出的设备。

- 在仓库根目录运行 `python3 -B scripts/Jarvis-Mobile-Install.command --install` 构建、签名并安装。升级请沿用原开发团队和应用标识，保留原 App。若个人团队无法注册默认标识，在 Xcode 配置自己的 `MOBILE_APP_ID` 并用 Xcode 安装。以下脚本仅用于默认标识。
- 使用 `python3 -B scripts/Jarvis-Mobile-Install.command --check` 前保存手机上的草稿。它会重新打开手机 App 以获取本次连接结果，不更改配对或提交任务。手表上打开「Jarvis 随行」并点刷新。等待 iPhone 报告版本匹配，旧缓存不代表本次安装成功。
- 手机已安装但锁屏时，只需解锁打开 Jarvis。开发机还可用 `python3 -B scripts/Jarvis-Mobile-Install.command --launch` 重试启动检测，使用 `--verify` 核对签名、到期日和版本。
- **个人团队请从 Mac 直装手表**。手机与手表已配对时，Xcode 仍需要单独连上手表。安装脚本会先核对手机版本，再尝试直连手表。手表解锁靠近 Mac，开启 Wi-Fi，尽量使用允许设备互通的同一网络，在 [Xcode 设备管理](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub)中确认可连接。[个人团队的描述文件有效期为 7 天](https://developer.apple.com/help/account/basics/about-your-developer-account)，到期需重签。
- 手机 Watch App 转圈后又变回「安装」，若日志同时出现 \`MIInstallerErrorDomain 111\` 和 \`free provisioning profile\`，表明系统在校验安装来源时拒绝了这次转装。保留配对，用下方的手表直装入口。若 Xcode 返回 \`RemotePairingError 1001\` 并提示超时，先解决 Mac 到手表的连接。
- **只更新手表**。手表和 iPhone 都与 Xcode 连通，手机版本与本地已签名组件匹配时，执行 `python3 -B scripts/Jarvis-Mobile-Install.command --watch`。脚本在表上缺少应用或版本较旧时才安装，不卸载、不重配。
- 手机的[随行版安装状态](https://developer.apple.com/documentation/watchconnectivity/wcsession/iswatchappinstalled)与[当前可连接状态](https://developer.apple.com/documentation/watchconnectivity/wcsession/isreachable)分开判断。历史记录、上次回报的版本和手机包内的版本都不能单独证明表上正在运行的版本。
- Mac 的 `.dmg`、未签名归档和个人真机开发包都不能用来向同事分发手机应用。多人试用建议另行准备 Apple Developer Program、APNs、隐私说明和 TestFlight。

## 排障与退出

| 现象 | 处理 |
| --- | --- |
| 手机能上网，扫码仍失败 | 核对 Mac 与手机的系统时间，重新生成配对码。换蜂窝网络排除企业网对外部 HTTPS 或证书的限制，避免关闭证书校验 |
| 手表显示「等待 iPhone」 | 在手机上打开 Jarvis，再打开随行版并刷新。手机设置会显示当前手表安装状态，收到手表请求后可显示构建号 |
| 应用显示「尚未收到 Mac 回执」 | 先在电脑核对结果。手机不会在网络恢复时自动重发指令 |
| 看不到会话或操作按钮 | 在 Mac「设置 → iPhone」核对这台设备的授权。检查隐私模式、对应 Agent 的 Hook 和桌面端支持情况。Mac 需保持唤醒并运行 Jarvis Island |
| 要撤销手机访问 | Mac 点「断开并撤销」或手机点「断开并撤销配对」。等服务器确认后退出。若离线，恢复网络后从仍在线的一端撤销，必要时按运维说明注销 Mac 配置 |
