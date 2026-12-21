# 验收与发布

[0.7.0 预览版](https://github.com/sunnyhuihui/jiavis-island/releases/tag/v0.7.0) · [Mac 安装步骤](../README.md#安装) · [手表安装与限制](watch.md)

Mac 最低部署目标为 macOS 13，构建时使用 macOS 14 SDK 或更高版本。源码可独立构建，构建脚本默认不上传产物，应用不会自动更新。

## 0.7.0 主要变化

- **会话**　支持富文本、代码、图片与本地文件卡片，默认折叠工具调用。对接条件满足时，可向 Codex 或 WorkBuddy 补充指引、请求停止。Codex 和 Claude Code 可选择本次会话托管，默认关闭。
- **启动器**　支持从访达拖入应用或文件、拖动键帽交换绑定，优化当前应用的窗口总览。Jarvis 01 提供浅色、深色和动态头像。
- **Apple Watch**　新增 watchOS 工程、Mac 配对设置、同网前台提醒、限范围的一次允许或拒绝、回执和稍后提醒。提供模拟器演示。真机与 iCloud 后台推送仍待验证。
- **分发**　Mac DMG 和应用 ZIP 包含相同的双架构应用，均使用临时签名，尚未公证。Watch 工程随源码提供，须自行开发签名。

## 从干净目录验证

```sh
make test
make release
cd dist
shasum -a 256 -c SHA256SUMS
codesign --verify --deep --strict --verbose=2 jiavis-island.app
lipo -archs jiavis-island.app/Contents/MacOS/jiavis-island
lipo -archs jiavis-island.app/Contents/Helpers/jiavis
jiavis-island.app/Contents/Helpers/jiavis doctor
```

测试在临时目录中构造日志和客户端设置，调用调试版 CLI，检查事件、权限、快捷键注册和原生数据传递。测试时需要可用的 macOS 图形会话。安装 Node.js 后还会运行 OpenCode 状态映射测试。Python 3 用于离线模型适配器检查。测试中的模拟问题只在独立目录中传递，覆盖并发、超时、断连、回传、头像重载与隐私切换。

仅装 Command Line Tools 的机器可能出现 SwiftPM 查询 XCTest 平台路径的警告。本仓库通过独立检查程序运行测试。Apple ld 1053.12 在部分 Release 链接中会触发 Layout.cpp 断言，构建脚本对此版本切换到同套工具链的经典链接器。

## Apple Watch

使用完整 Xcode 和安装好的 watchOS 模拟器运行。Mac 同网测试需要 macOS 15 或更高版本和 Swift 6。测试会启动仅限回环地址的独立 Mac 助手，请依次执行，避免另一轮测试占用同一端口。

```sh
make watch-build
make watch-test
make watch-archive
```

从源码包重建时，检查工程和共享方案已包含，未打包本机签名或 Xcode 用户目录。未签名归档只用于验证结构，真机与发布需使用[正式签名流程](publishing.md)。

## 产物

`make release` 从 Info.plist 读取版本，构建 arm64 和 x86_64 两个切片，合并后先签名内置工具，再签名外层应用。打包脚本检查双架构、DMG 校验和、解压后的严格签名和 CLI 启动。源码包只收录项目代码、使用说明、示例图片、测试、集成和构建脚本，不收录编译缓存或本机配置。

| 文件 | 用途 |
| --- | --- |
| dist/jiavis-island.app | 本机运行，正式使用前放到固定位置 |
| dist/jiavis-island-版本-universal.dmg | 可拖放的磁盘镜像，带 Applications 入口 |
| dist/jiavis-island-版本-universal.zip | 应用压缩包 |
| dist/jiavis-island-版本-source.zip | 独立的开源代码目录 |
| dist/SHA256SUMS | 以上三个分发文件的 SHA-256 |
| dist/Jarvis-Watch-版本-unsigned.xcarchive | 单独执行 `make watch-archive` 生成的设备检查归档 |

## 发布边界

本地 ad hoc 签名只便于测试本机产物。外部下载后可能受到 Gatekeeper 限制。向公众分发前需要开发者自行配置 Developer ID，使用 `SIGNING_IDENTITY` 指定签名身份，并按 [Apple 公证流程](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) 对待发布产物完成公证、装订与校验。最终归档变化后重算校验值。仓库不保存证书或凭据，也不自动对外提交或发布。

## 交互验收清单

- [ ] Apple Watch 在 40 mm 和 46 mm 首屏都能打开配对、体验和提醒。系统定时通知可设置、取消和触发。
- [ ] Mac 默认未连接，不监听局域网。确认配对后可以收测试卡片。手表允许一次和拒绝只影响原请求，断开和隐私模式清除项目名与授权。
- [ ] 有效期、重复答复、Mac 抢先处理、网络中断、锁屏和电耗在真机上分别验收。云签名版另测正式推送、回执和删除。

- [ ] 在有刘海和外接显示器上展开、收起、固定、切换屏幕，确认不抢走前台编辑器焦点。
- [ ] 切换浅色、深色、跟随系统和头像布局。上传自选图片后重启，再恢复默认。验证低电量或减弱动态效果时停止动画。
- [ ] 用可丢弃的测试项目验证单次允许、拒绝原因、脚本自定义回答、关闭交互和回退。修改已允许文档的内容后确认重现提示。
- [ ] 点开和关闭会话，核对新增消息、HTML、表格、本地图像和文件、默认隐藏工具、等待提醒、隐私模式和停止跟随。
- [ ] 使用隔离的 App Server 线程验证发送指引、过期轮次被拒绝、中断和最终状态。桌面控制另测客户端版本、重名、已有草稿及无辅助功能权限的跳转提示。
- [ ] 在临时测试项目中单独启用会话托管。核对另一项目或会话仍需手动确认，提问与认证提示不被代答。停用后检查下一次请求。
- [ ] 从历史找回引用，核验离线文件被跳过、清空历史保留当前暂存区和原件。
- [ ] 发起真实 Codex、Claude Code、Gemini CLI 和 WorkBuddy 会话，比较进行中、提问、完成、中断及日志过期状态。冷启动不重放历史通知。
- [ ] 观察进行中、等待和结束后的用时。验证两种限额窗口、过期隐藏、悬停上下文余量以及停用数据源时的行为。
- [ ] 对每种可选客户端做一次完整回合，检查安装前后配置差异、Hook 信任、拒绝授权和移除。不要使用包含敏感文档的项目做试验。
- [ ] 从访达多选拖入文件和目录。预览并复制到其他应用，重启后检查置顶和恢复。移除引用后检查原件。
- [ ] 从其他应用单按 Option 或按备用 ⌥J，检查搜索、回车、Esc、从访达多选拖入、键帽交换、空键移动、空位不足与四种目标。切换不同输入法复核物理键位。
- [ ] 在其他应用按 ⌥1，检查目标显示、再按隐藏、恢复时文档未变化。长按 1 不应连续切换，松开 Option 不应再弹出启动器。
- [ ] 长按 Option 查看键盘，按数字直达或松开后进入普通启动器。检查未绑定的 Option 组合能否交给前台应用。
- [ ] 打开同一应用的多个普通窗口，对比窗口键角标和当前桌面。用数字 1 左侧的键配合 Option 打开该应用的窗口总览，切换窗口并按 Esc 返回。
- [ ] 用实体键盘验证左右 Option、fn、录制的普通键、系统组合键、原有冲突工具、拒绝输入监控和重新授权。
- [ ] 在干净的 Intel 与 Apple Silicon 设备上验证安装、登录项、升级和卸载。检查签名身份与公证状态。

清单用于逐次验收，构建通过不会自动勾选未执行的硬件或客户端测试。
