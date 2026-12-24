# Jarvis 上架与试用手册

**建议先让同事用 TestFlight 试 Apple Watch 版，Mac 完整版走 GitHub 与 Developer ID 公证。** 两端验证过送达、回执和隐私后再提交手表正式版。Mac App Store 单独评估沙盒版本。两条路径可并行，发布时分别标版本、能力与安装要求。

[0.9.2 GitHub 预览版](https://github.com/sunnyhuihui/jiavis-island/releases/tag/v0.9.2) 提供 [Mac 试用安装包](../README.md#安装) 和全套源码。优先构建 [iPhone、实时活动与随行 Watch](mobile.md)。下文涉及独立 Watch、CloudKit 的步骤仅适用于原有独立项目。手机方案采用自托管中继和 WatchConnectivity，后台推送需另配 APNs。

`make release` 默认生成本地签名的 Mac 包。`make watch-archive` 生成未签名归档供检查。两条命令都不会注册标识、联系测试员或向 Apple 上传构建。

## 一、需要产品负责人做的决定

| 决定 | 首次建议 | 做完的标志 |
| --- | --- | --- |
| 发布主体 | 个人项目先评估个人名义和公开姓名。如需公司名，使用有授权的组织账户 | 完成双重认证与[开发者计划注册](https://developer.apple.com/help/account/membership/program-enrollment/)。标准年费 99 美元，以结算地区为准。组织还需核对法人资格、D‑U‑N‑S 和签约权限 |
| 名称与范围 | 先免费试用，首发用简体中文。确认 Jarvis 名称可用、商标与图标授权，示例不含真实工作内容 | 同事测试范围、对外名称和首发地区明确 |
| 用户数据 | 默认关闭连接，优先同网。仅在真机验证后提供 iCloud 选项 | 公开且无需登录的隐私政策和支持网址、反馈渠道、移除数据步骤均可访问 |
| 版本 | 每个上传构建递增 build，外层与 Watch 目标保持同号 | Git 标签、App Store 版本、下载包及变更说明一致 |

若准备在中国大陆商店提供，先根据实际联网服务、主体和类目核实备案及资质要求，再选择地区并提交对应资料。Apple 将 ICP 等材料列为部分应用适用，不能仅凭工具类定位推断是否豁免。[地区及合规信息](https://developer.apple.com/help/app-store-connect/reference/app-information/app-and-compliance-information/)

## 二、先把 Watch 装到自己的手表

1. 在 Mac 的完整 Xcode 中登录开发团队。按系统提示让配对 iPhone 与 Apple Watch 信任开发环境、启用所需的开发者模式。等待 Xcode 的设备管理界面能选到实体 Apple Watch。不要用模拟器或 Mac 的标识代替手表设备。
2. 打开 [JarvisWatch.xcodeproj](../Watch/JarvisWatch.xcodeproj)，选择 `JarvisWatch` 方案。为 `Jarvis` 和 `JarvisWatch` 两个目标选同一 Team 与匹配的签名配置。注册可用的显式 App ID。下表是工程默认值，尚未代表 Apple 已分配这些标识。
3. 第一次保留 `JARVIS_CLOUD=NO`。选手表运行 Debug，先用「体验一下」和「稍后提醒」验证通知，再按[配对指南](watch.md)与自己的 Mac 核对数字。仅用样例项目、无敏感内容的请求。
4. 由 Mac 发测试提醒，在表上完成一次允许、一次拒绝。再验证操作过期、网络中断、Mac 先处理、重复点按、开启隐私模式。逐次核对原客户端结果。断网时不把未回执的操作当作成功。
5. 如没有签名和受信任的手表，可先用 `make watch-demo` 和 `make watch-test` 跑模拟器。用 `make watch-archive` 检查设备包。上述测试不替代佩戴时的通知、耗电和真实网络验收。

| 目标 | 工程默认值 | 说明 |
| --- | --- | --- |
| iOS 容器 Jarvis | `app.jiavis.wrist` | Watch-only 记录的外层标识，工程变量 `JARVIS_APP_ID`，没有独立 iPhone 界面 |
| JarvisWatch | `app.jiavis.wrist.watchkitapp` | 跟随外层标识，watchOS 10 起 |
| Mac 完整版 | `app.jiavis.island` | 已有设置与安装位置依赖它。更换时需同时迁移偏好、权限和脚本，更新打包校验 |
| 可选 iCloud 容器 | `iCloud.app.jiavis.island` | 两端均需获同一容器授权。可用 `JARVIS_CONTAINER_YES` 覆盖 |

## 三、离开 Mac 后也能收到通知

同网模式只在手表前台取新卡片。切换到后台后需要已配置的 CloudKit 与系统远程通知。Apple 可能延迟送达，原客户端始终保留处理入口。不要把超时改成自动放行。

1. 在开发者账户分别核对 [watchOS 能力](https://developer.apple.com/help/account/reference/supported-capabilities-watchos/)和 [macOS 能力](https://developer.apple.com/help/account/reference/supported-capabilities-macos/)。为 Mac 与实际运行的 Watch App ID 关联同一个 iCloud 容器，在手表目标启用 Push Notifications。更新两端的描述文件。[CloudKit 配置](https://developer.apple.com/documentation/cloudkit/enabling-cloudkit-in-your-app)
2. Watch 目标设置 `JARVIS_CLOUD=YES`，工程会带入 `JarvisWatch.entitlements`。在 Xcode 里核对容器、签名和开发环境的推送权限。Mac 设置同名开关，传入本机签名身份和对应 Mac 描述文件。签名材料请保存在源码树外。
3. 在开发环境建立下列记录及索引，用同一测试 Apple 账户逐项验收。先在手表授权通知并订阅，再在 Mac 设置连接 iCloud，发送测试提醒。在手表 App 退到后台、锁屏和离开局域网时分别记录结果。[watchOS 更新机制](https://developer.apple.com/documentation/watchos-apps/keeping-your-watchos-app-s-content-up-to-date)
4. 确定字段后在 CloudKit Console [部署架构到 Production](https://developer.apple.com/documentation/CloudKit/deploying-an-icloud-container-s-schema)。不要复制开发数据。TestFlight 必须与生产环境的 Mac 配对，再做一次全流程。检查最终分发签名的 iCloud 容器、环境及推送授权，避免把开发推送配置送审。

```sh
# 仅为本机构建。参数由有权限的开发者在本机提供
JARVIS_CLOUD=YES JARVIS_CLOUD_ENVIRONMENT=Development \
SIGNING_IDENTITY="$MAC_SIGNING_IDENTITY" JARVIS_MAC_PROFILE="$MAC_PROFILE_PATH" \
JARVIS_CONTAINER_YES=iCloud.app.jiavis.island make build
```

CloudKit 私有库的记录类型为 `JarvisSignal`，记录名为本次随机 UUID。不要创建公开数据表或自建公网转发端口。

| 字段 | 类型 | 配置 |
| --- | --- | --- |
| `kind`、`source` | String | 各自设为 Queryable。用于通知分类与清理当前安装创建的记录 |
| `sentAt` | Date/Time | Queryable 和 Sortable，按最新时间列出 |
| `payload`、`choice` | 加密 Bytes | 由 `CKRecord.encryptedValues` 写入，独立存卡片及一次选择，勿建查询索引 |
| `outcome` | 加密 String | 由 Mac 写入最终处理回执 |

## 四、TestFlight 和 App Store

- [ ] 在 [App Store Connect 的 Watch 流程](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-watchos-app-information)中新建 App 选 **iOS**，使用外层标识。填名称、主语言、SKU。Watch-only 只交 Apple Watch 截图。若之后新增 iPhone 界面，按当时要求补齐。
- [ ] 准备[商店文案及审核说明](watch-store.md)。核对年龄分级、分类、支持与隐私网址、第三方内容权利、审核联系方式、价格和地区。按[截图规范](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications)准备同尺寸真界面截图。现有 416 × 496 原图可作候选，最终按送审批次复核。
- [ ] 根据最终实际行为填[隐私信息](https://developer.apple.com/help/app-store-connect/manage-app-information/manage-app-privacy/)及[加密与出口合规问卷](https://developer.apple.com/help/app-store-connect/manage-app-information/determine-and-upload-app-encryption-documentation)。检查 Privacy Manifest、诊断 SDK、TLS、本地配对、云字段和删除机制，不能直接沿用模拟器结论。
- [ ] [核对上传要求](https://developer.apple.com/support/upcoming-requirements/)。2026 年 4 月起的基线为 Xcode 26 与相应的 26 版 SDK 或更新版本。构建 SDK 和最低部署目标可以不同。提交当天以 Apple 要求和 Xcode 验证为准。
- [ ] 在 Xcode 选择通用 watchOS 设备，Product → Archive，Organizer 中 Validate App，选择 App Store Connect 上传。必须是已签名分发构建。确认 build、图标、两个 Bundle ID、权限和环境，保留归档以便符号化。
- [ ] 先做内部测试。朋友、同事建议用[外部测试组](https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers)，第一版按要求通过 Beta 审核后，邀请 5 至 10 人，不给普通测试员后台管理权限。构建有效期最长 90 天。[TestFlight 说明](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview/)
- [ ] 达到[试用验收条件](roadmap.md)后选定构建，填入可复现步骤和实际使用限制。开放真实可用的审核环境，准备 Mac 依赖的安装说明、无敏感数据的演示视频和支持联系人。通过 App Review 后建议手动发布，先看反馈再扩大地区。

## 五、Mac 两种发行方式

**GitHub 完整版。** 开源代码保留构建与测试说明。双架构包使用 Developer ID Application 签名，保留 Hardened Runtime，校验内置命令行，再公证、装订、重新计算下载摘要。用一台没有开发环境的 Mac 从实际下载入口安装并做升级及卸载回归。[Apple 站外分发](https://developer.apple.com/macos/distribution/) · [本地验收](release.md)

**Mac App Store 版。** 需按 [App Review Guidelines 2.4.5](https://developer.apple.com/app-store/review/guidelines/) 和 [App Sandbox](https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox) 单独验证。优先做能独立工作的启动器、用户授权目录和文件暂存。逐项测试全局热键、应用窗口、日志读取、外部 Hook 写入、辅助功能控制、CLI、临时 TLS 证书生成。无法满足沙盒和审核约束的功能应裁剪，并在商店页说明差异。当前 Mac 包未经沙盒验收，不能直接作为商店构建。

两个版本都应提供隐私政策、真实支持渠道、权限撤销和数据删除步骤。发布后保留此前可用的 Mac 版本和迁移说明。发现误授权时优先暂停腕上回复、暂停分发并通知受影响测试者。
