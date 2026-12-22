# SimpleBookkeeping

Swift + UIKit + SnapKit + WCDB.swift 开发的本地记账应用。主应用与图片分享扩展最低支持 **iOS 15.0**，支持 iPhone 和 iPad。

## 运行

本机已安装依赖，直接打开 **`SimpleBookkeeping.xcworkspace`**，选择 **`SimpleBookkeeping`** 和 iPhone 模拟器，按 `⌘R`。不要单独打开 `.xcodeproj`，否则找不到 CocoaPods 模块。

换电脑或未检出 `Pods/` 时，在项目根目录运行：

```bash
LANG=en_US.UTF-8 pod install --deployment
open SimpleBookkeeping.xcworkspace
```

工程使用 Xcode 16 引入的同步文件夹格式。已验证环境：Xcode 27.2、CocoaPods 1.17.0。依赖版本由 `Podfile.lock` 固定：SnapKit 5.7.1、WCDB.swift 2.1.16、WCDBOptimizedSQLCipher 1.4.8。

## 试记一笔

1. 将 [示例账单](Examples/示例账单.png) 保存到相册，或拖到已启动的 iPhone 模拟器窗口。
2. 打开SimpleBookkeeping，点「从相册记账」，选择图片。应自动记入 **松间咖啡 · 餐饮 · 支出 ¥38.50**，不是优惠前的 ¥42.50。应用会切换到图片中的交易月份（2026 年 12 月）。[查看模拟器实测截图](Examples/记账效果.png)。
3. 也可以在「照片」等 App 打开一张图片，点系统分享 →「SimpleBookkeeping」。首次使用可能需要在「更多」里查找。扩展可直接保存，无需先打开主应用。主应用回到前台会重新读取账本；跨月交易请切换到交易所在月份。
4. 点任意账单可以更正或删除。在首页点「手动记」可以不使用图片创建记录。

## 识别范围和隐私

- 一次一张图片、一笔人民币交易。系统选图器只提供选中的图片，无需授权读取整个相册。Vision 在设备端读取简体中文和英文；选取 iCloud 照片时系统可能需要先下载原图。
- 优先提取实付金额，结合收支方向、交易状态与识别置信度判断。未完成交易、外币、多个候选金额或疑似重复时，显示核对页，不直接入账。完全相同的图片数据不会重复保存；重新压缩后按同日、金额、方向和商家辅助判断。
- 缺少日期时默认当前时间；字段、金额和分类是规则推断，无法保证所有商家和票据格式都正确。**不会自动付款、读银行账户或后台扫描整个相册**。
- 主应用和扩展使用同一 App Group 中的 `ledger.db`。金额用整数分存储。只保存记账字段和图片摘要，不保存原图或整段识别文本。没有应用内云同步、独立数据库口令或备份恢复功能；卸载或更换 App Group 可能导致原有账单不可用。

## 真机签名

模拟器可以直接运行，真机需要支持 App Groups 的 Apple 开发团队：

1. 在 `Config/Shared.xcconfig` 把 `LEDGER_BUNDLE_ID` 换成自己的唯一标识。扩展默认追加 `.share`，共享组默认添加 `group.` 前缀；也可以显式配置 `LEDGER_APP_GROUP`。
2. 在 Xcode 中为 `SimpleBookkeeping`、`SimpleBookkeepingShare` 两个 Target 选择同一 Team。在 Signing & Capabilities → App Groups 中确认两个 Target 均已注册并勾选同一个共享组，与配置中的 `LEDGER_APP_GROUP` 一致。两个 Target 共用 `Config/Ledger.entitlements`。
3. 选择设备运行 `SimpleBookkeeping`。如果出现无法打开共享账本的提示，检查两个描述文件和共享组，而不是改用独立的应用沙盒。

## 工程组织与测试

- `App/`：UIKit 生命周期、SnapKit 首页、按日明细、月份选择和 PHPicker 入口。
- `Share/`：系统图片分享扩展、入账结果和核对入口。
- `Shared/`：共用编辑页、Vision 图片读取、账单解析规则、金额模型及 WCDB 表映射与事务。
- `Tests/`：金额、状态、日期、收支、图片识别与 WCDB 增删改查、并发防重测试。选择 `SimpleBookkeeping` 后按 `⌘U` 运行，测试使用临时数据库。

已在 iOS 26.5 模拟器实测相册导入和系统分享，另已通过未签名的 iOS Release 编译。两个产物的最低版本均为 15.0；未在 iOS 15.0 实机运行。
