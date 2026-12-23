# iOS 应用模板（GitHub Mac 构建）

这是一个最小可用的 SwiftUI iOS 应用模板，用 GitHub Actions 的 macOS
构建机（`macos-26`）编译，不需要自己的 Mac。

## 怎么用

1. 在 GitHub 新建一个仓库，把本文件夹里的全部文件推到仓库根目录
   （包括隐藏文件夹 `.github`）。
2. 打开仓库的 **Actions** 页，选 **Build iOS IPA (unsigned)**，
   点 **Run workflow**；或者直接往 `main` 分支推送代码，会自动构建。
3. 构建成功后，在该次运行页面底部的 **Artifacts** 里下载
   `MyApp-unsigned-ipa`，里面是 `MyApp-unsigned.ipa`。

## 重要说明

- 产出的是**未签名 IPA**，不能直接双击安装，也不能上架 App Store。
  自己用需要通过 AltStore、SideStore 等工具用自己的 Apple ID
  重新签名侧载（免费 Apple ID 签名一般 7 天过期，需要续签）。
- 要上 TestFlight 或 App Store，需要苹果开发者账号（每年 99 美元），
  并把证书和描述文件放进仓库的 Actions Secrets 里做签名构建，
  工作流需要另外改。
- 私有仓库的 macOS 构建分钟消耗比 Linux 快得多，免费额度以
  GitHub 账号的账单页为准；公开仓库的 Actions 额度通常更宽松。
- 改应用名、图标和功能：改 `project.yml` 里的名字和
  `App/` 文件夹里的 Swift 代码即可，Xcode 工程由 XcodeGen
  在构建时自动生成，不用手工维护 `.xcodeproj`。
