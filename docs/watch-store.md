# Jarvis Watch 商店与试用材料草稿

用于准备简体中文商品页和 TestFlight。正式发布前按已签名构建重验，补齐实际发行主体、可用名称、支持地址和可访问的隐私政策。不要把未验证的后台推送、适配范围或延迟写成承诺。

## 商店文案

| 项目 | 建议内容 |
| --- | --- |
| 名称候选 | Jarvis 腕上助手 |
| 副标题 | 在手表上查看并回应 Mac 任务 |
| 类别 | 效率 |
| 关键词 | 编程,任务,开发,工作,进度,待办,提醒,确认,效率,助手 |
| 首发语言 | 简体中文 |

**介绍**

走开一会儿，也能知道哪项工作需要你。打开 Jarvis，看一眼任务状态，核对正在等待的操作，选择允许一次，或拒绝本次请求。

- **只看需要关心的事。** 优先显示即将超时的请求，再查看最近完成或出错的任务。
- **每个决定都有上下文。** 先看来源、项目和具体操作，再在表上答复。以 Mac 回执为准。需要细读的操作会提示你回到电脑。
- **给自己留个提醒。** 选择 5、15 或 30 分钟后再看工作进展，随时可以取消。
- **先体验再连接。** 用示例卡片试一遍，所有体验操作都留在表上。

本地提醒和体验可以独立使用。真实任务需要运行兼容的 jiavis-island Mac 工作台并完成配对。同网版在手表 App 打开时刷新，要求 macOS 15 或更高版本以及双方网络可达。腕上回复需在 Mac 启用兼容客户端的审批接入，只支持部分查询和文档读取。拒绝作用于本次请求，不保证停止整个任务。

## 截图顺序

| 画面 | 要回答的问题 |
| --- | --- |
| [核对查询并做决定](images/watch-request.png) | 我在手表上能直接做什么 |
| [收到 Mac 回执](images/watch-receipt.png) | 我怎么知道操作生效了 |
| [稍后提醒](images/watch-reminders.png) | 离开工位时能否稍后再看 |
| [连接和体验](images/watch-home.png) | 第一次打开从哪里开始 |

当前四张候选截图来自同一尺寸的模拟器，使用独立测试数据。最终按[官方截图规范](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications)检查尺寸、透明度、本地化和应用实际效果。演示短片仅供交流，不作为已合规的商店预览视频。

## App Review 说明草稿

This is a watch-only app. No Jarvis account is required. On first launch, tap “体验一下” to open an isolated example inbox. Select “允许一次” to allow the example query. To repeat, scroll down to “再体验一次” and select “拒绝”. This mode never sends commands or modifies a computer.

To test a local notification, open “稍后提醒”, tap “10 秒测试”, grant notification permission and wait for ten seconds. To test cancellation, select “5 分钟后” and then “取消提醒”.

Live requests require a compatible Mac with jiavis-island running and opt-in integration for the original agent. In the Mac Apple Watch settings, start a local pairing session. On Watch, tap “连接 Mac”, enter the local address, compare the eight digits and approve on Mac. A test alert can be sent from the Mac. Local connections update while the Watch app is in the foreground. The Mac checks each response against the original live request. No arbitrary command entry is provided.

提交前提供一个审核可取得的 Mac 构建、对应版本的使用说明、完整演示路径和可联系的支持人员。若包含云提醒，补充生产环境测试步骤和授权说明。核实[审核指南 2.1、4.2 与 5.1](https://developer.apple.com/app-store/review/guidelines/)要求。演示数据不能替代审核所需的真实功能。

## TestFlight 邀请文案

想请你戴着 Apple Watch 试用一周 Jarvis，看看有哪些提醒真的能帮你少切一次窗口。先用「体验一下」，熟悉后再和自己的 Mac 配对。只在临时测试项目里试审批，别用工作机密或个人资料。遇到无法确认、状态不一致或通知过多，欢迎直接通过 TestFlight 反馈。

**建议附带的信息**

- 手表型号、watchOS、Mac 系统和应用版本、连接方式。
- 当时 App 是否在前台，是否有专注模式，手表是否已解锁。
- 期望结果、实际页面提示、Mac 上的实际结果、发生时间和大致等待时长。
- 请先遮住项目、文件名、聊天、验证码和任何身份信息。不要提交配对数字、整份日志或密钥。

## 提交前缺一不可

- [ ] 名称可用、图形与第三方素材权利已核对，测试邀请与审核联系方式有效。
- [ ] 支持页、隐私政策、撤销权限及删除记录说明均可在外网匿名打开。按最终版本填写隐私与加密问卷。
- [ ] 截图使用实际送审功能，商品页和审核说明与当前构建一致。
- [ ] 同网和可选推送的权限、失效处理、试用期限、必要的 Mac 下载入口均已通过真机复核。
- [ ] 只在取得发布授权后提交。遇到误操作可在 Mac 关闭交互并断开。
