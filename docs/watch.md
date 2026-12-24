# Apple Watch 独立版与兼容说明

**新用户请从 [iPhone 与 Jarvis 随行](mobile.md) 开始。** 0.9.2 的进行中、历史任务与手动刷新在随行版中提供。随行版随手机版安装，复用 iPhone 配对。以下为现有独立版用户保留的源代码与同网、CloudKit 说明，两种连接方式不同时启用。

用手表查看工作提醒，确认一次操作，或把需要细读的内容留在 Mac 上。部署目标为 watchOS 10 或更高版本。手表可独立运行，无需另装 Jarvis iPhone 客户端。

<p align="center">
  <img src="images/watch-home.png" width="196" alt="Jarvis 01 欢迎页和体验入口">
  <img src="images/watch-request.png" width="196" alt="在手表上核对项目与 git status">
  <img src="images/watch-receipt.png" width="196" alt="手表收到 Mac 的拒绝回执">
  <img src="images/watch-reminders.png" width="196" alt="设置 5、15 或 30 分钟后的本地提醒">
</p>

上图来自 46 毫米模拟器，任务内容来自独立测试环境。[下载 0.7.0 模拟器录屏](https://github.com/sunnyhuihui/jiavis-island/releases/download/v0.7.0/Jarvis-Watch-0.7.0.mp4)

**独立版仅供开发与兼容验证。** Mac DMG 只安装 Mac 应用，手机和手表需要各自签名，目前没有 TestFlight 或 App Store 下载入口。

## 怎样选

| 使用方式 | 适合场景 | 实际限制 |
| --- | --- | --- |
| 体验一下 | 不连接任何设备就熟悉按钮 | 示例任务只在表上变化 |
| 稍后提醒 | 过 5、15 或 30 分钟回来看进度 | 需允许系统通知，只保留最后一次。可取消，不能延长审批时限 |
| 同网 | 在办公室或家中抬腕查看 Mac 消息 | 手表 App 处于前台时刷新。锁屏或切到后台后不承诺送达 |
| iCloud | 在其他网络接收后台通知 | 两端需配置同一 CloudKit 容器、环境和个人 Apple 账户。默认构建不含该能力，签名与真机推送待验证 |

同网和 iCloud 二选一。接入自己的 Mac 前，先用「体验一下」尝试「允许一次」「拒绝」，再用「稍后提醒 → 10 秒测试」确认系统通知设置。

## 第一次安装到手表

只想先看交互，可用下方的 `make watch-demo`。安装到自己的手表需要完整 Xcode、与设备系统兼容的 watchOS 支持和可用的 Apple 开发签名。

1. 下载并解压 [0.9.2 完整源码](https://github.com/sunnyhuihui/jiavis-island/releases/download/v0.9.2/jiavis-island-0.9.2-source.zip)。保留整个目录，Watch 工程会引用同级 `Sources` 中的共享代码。
2. 在 Xcode 添加自己的开发账户并连接手表。以 Xcode 27 为例，在 [Device Hub](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub) 添加附近的设备，按提示完成配对。若手表要求开启「设置 → 隐私与安全性 → 开发者模式」，重启后还需确认。已配对的设备可直接选用。
3. 打开 `Watch/JarvisWatch.xcodeproj`，在项目的 Build Settings 中把 `JARVIS_APP_ID` 改为自己团队可用的唯一标识。为 `Jarvis`、`JarvisWatch` 两个目标选择自己的 Team 和自动签名，保留手表目标的 `.watchkitapp` 后缀。不要提交个人签名配置。
4. 选中 **JarvisWatch** 方案和已解锁的实体手表，执行 Product → Run。手表上出现 Jarvis 并能进入「体验一下」后，再进行下面的应用内配对。Xcode 的设备配对与 Jarvis 的 8 位数字核对各自独立。

**Xcode 显示已配对，安装仍超时**　先检查手表「设置 → 无线局域网」中的实际连接。对于 Xcode 27，建议让手表和 Mac 直连允许设备互访的同一 Wi-Fi。手表与 iPhone 的蓝牙连接无法证明开发连接已就绪。企业网和访客网可能隔离设备，即便网络名称相同。可换到可信的家庭主网络再试，无需先解除原有配对。参考 [Apple 关于手表开发连接的说明](https://developer.apple.com/videos/play/wwdc2026/8014/?time=1141)。

## 连接自己的 Mac

1. 同网模式要求 Mac 运行 macOS 15 或更高版本。可使用 0.9.2 的 Mac 通用包，或使用 Xcode 16 或更新版中的 Swift 6 编译。打开 jiavis-island 的「设置 → Apple Watch」。
2. 选择是否接收完成、失败提醒。请求提醒始终开启，项目名、腕上回复默认关闭。想在手表答复时，到「接入 Agent」选择 Codex 或 Claude Code 的审批 Hook，开启「在刘海确认与回复」。检查客户端自己的 Hook 信任设置，再回到手表页依次打开「显示项目名」「在手表上允许一次或拒绝」。
3. 选择 Mac 的 Wi-Fi 或有线局域网地址，点「开始同网配对」。在表上打开「连接 Mac → 输入 Mac 地址」。如果地址不是 192.168 开头，先点键盘下方的「清空」。
4. 两分钟内输入地址并点「配对」。逐位比较两端的 8 位数字，完全一致才在 Mac 点「一致，允许连接」。陌生请求、数字不符都应拒绝。
5. 在 Mac 点「发送测试提醒」，表上应出现 Jarvis 测试记录。连接最长 8 小时，Mac 退出后作废。可随时在任一端断开。手表离线断开时，建议也在 Mac 断开。
6. 开启 Mac 隐私模式会断开手表和暂停回复。断开后会重置项目名和腕上回复权限。再次连接时按需启用。

![Mac 上的手表设置，使用示例地址](images/watch-settings.png)

连接中断时，先在手表点「重试连接」。Mac 已重启或地址变化时，点「断开连接」，回到 Mac 重新配对。如果仍连不上，核对地址、系统局域网权限、应用防火墙和 Wi-Fi 客户端隔离。组网必须允许手表或配对的 iPhone 访问 Mac 选中的局域网地址。仅接受 RFC 1918 范围的 IPv4 地址。不要将服务映射到公网。

## 看到确认时

卡片优先显示即将超时的请求。请先看来源、项目名和操作，再做决定。上限为请求发起后 85 秒，实际以客户端连接是否还在为准。

| 表上状态 | 含义 |
| --- | --- |
| 允许一次 | 仅对这一条有效，不开启托管，不新增长期规则 |
| 拒绝 | 拒绝本次工具调用，Agent 后续行为由原客户端决定 |
| 请回 Mac 处理 | 只能提醒，没有腕上授权按钮 |
| 等待 Mac 回执 | 选择已写入 iCloud，Mac 仍需核对原请求和连接 |
| Mac 已允许一次或已拒绝 | 本机助手已收到决定。任务是否成功还要看实际结果 |
| 结果未确认、请求已结束 | 不自动重试。回 Mac 核对，避免重复操作 |

**腕上允许范围**限制在可完整显示、可复核的项目内操作。当前支持经过本机文档规则校验的 Claude Code `Read`，以及参数中只有一条完整命令的 `Bash`、`exec_command`、`shell_command`。识别的命令为 `pwd`、`ls`、`ls -la`、`git status`、`git status --short`、`git diff --stat` 和 `git diff --cached --stat`。不要仅凭命令名称信任陌生仓库或非预期请求。在手表上确认读取文档时，Mac 会再次核对内容摘要、路径和链接情况。

未开启回复、未知参数、脚本问题、需要手动验证、写入、删除和其他命令都留在 Mac。WorkBuddy、Gemini 等按已配置的来源接收状态提醒，不能代替其客户端作决定。Mac 已启用托管时，自动处理的请求不会再上表。

## 开发和验收

打开 [JarvisWatch.xcodeproj](../Watch/JarvisWatch.xcodeproj)，选择 JarvisWatch 方案。工程使用系统框架，无需额外 Swift 依赖。在 Xcode 组件中安装 watchOS 运行时。命令行需指向完整 Xcode。

```sh
make watch-build
make watch-demo
make watch-test
make watch-archive
```

默认使用独立模拟器。也可通过 `WATCH_UDID` 指定模拟器 UUID。Xcode 27 在 [Device Hub](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub) 里选择已启动的 Jarvis 模拟器。首次提醒测试如弹出系统通知授权，请只在模拟器中确认。

测试用调试版 Mac 助手、临时目录、模拟请求和回环地址。允许与拒绝分别验证到 Hook JSON 结果，不修改用户的 Agent 配置。归档命令生成未签名的设备归档，可检查架构和包结构，不能直接安装或上传。

实机安装需要 Xcode 中选定开发团队、可用的 App ID、匹配的描述文件和受信任设备。个人免费签名的能力和设备限制以开发者账户为准。参见 [Apple 能力列表](https://developer.apple.com/help/account/reference/supported-capabilities-watchos/)、[发布与签名](publishing.md) 和[隐私说明](privacy.md)。
