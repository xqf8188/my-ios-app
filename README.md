# edgeIP-forge iOS

CF 多地区优选 iOS 应用，网页版生成器 https://edge.weibreeze.com 的原生版。
给隧道节点找快的入口 IP，测完把节点地址换成优选 IP 即可。

## 下载

到本仓库的 **Releases** 页面下载最新版 `edgeIP-forge-unsigned.ipa`。

产出的是**未签名 IPA**，不能直接安装。用 AltStore、SideStore 等工具
以自己的 Apple ID 重新签名侧载（免费 Apple ID 签名一般 7 天过期，需要续签）。

## 功能

- 运营商标签：电信 / 联通 / 移动 / 其它，分开测分开用
- 勾选地区（可多选）：日本、韩国、香港、台湾、新加坡、荷兰、德国、美国
- 测速端口（可多选）：443、2053、2083、2087、2096、8443
- 每地区保留行数可调，一行一个 IP:端口
- 手机一键测速：抽样 Cloudflare 官方 IP × 选中端口测延迟，
  按落点机房（colo）分组排名；IP 可长按手动复制，每行有复制按钮
- 本地运行命令：Mac / Linux 与 Windows PowerShell 两版一键复制
- 手机脚本版：a-Shell mini 两行命令一键复制（完整版，含下载测速）
- 界面按网页版格式：黑底 + 亮蓝标题区 + 深灰卡片 + 胶囊勾选

测速前先关掉 Surge 等代理，晚高峰（20–23 点）测最准。
优选 IP 必须是 CF 官方 IP；地址填优选 IP，SNI / Host 填隧道域名。

## 构建

推送代码到 `main` 分支会自动用 GitHub Actions 的 macOS 构建机
（`macos-26`）编译，产物在该次运行页面底部的 Artifacts 里。
Xcode 工程由 XcodeGen 按 `project.yml` 在构建时自动生成。

上游项目：https://github.com/XWF8188/edgeIP-forge
