# H签名（HSigner）

类似轻松签 / 全能签的 iOS 签名容器，自己写、自己用。

## 功能

- 导入 P12 证书 + mobileprovision 描述文件 + 证书密码，保存多套证书（密码存系统钥匙串）
- 导入 IPA 本地签名（内嵌开源 zsign 引擎，全程手机本地，证书不上传）
- 插件注入：导入 `.dylib` / `.deb`，签名时勾选注入（deb 自动解出 dylib）
- 改 App 名字 / 包名、移除扩展、弱注入
- 签好的 IPA 在「已签名」页一键安装到桌面（本地小服务 + itms-services）
- Apple ID 申请开发者证书：证书页登录 Apple ID（双重验证）直接申请开发证书 + 描述文件，和 P12 证书一起存、签名时任选；免费个人证书 7 天有效

## 编译

GitHub Actions 云端 Mac 编译未签名 IPA（`.github/workflows/build.yml`）：
拉取钉死版本的 zsign 源码 → `tools/patch_zsign.py` 打 iOS 适配补丁 →
XcodeGen 生成工程 → 编译打包 `HSigner.ipa` 并发 Release。

本地工程结构：

- `HSigner/` SwiftUI 源码 + zsign 桥接（`ZsignBridge.mm`）
- `tools/patch_zsign.py` zsign 的 iOS 适配补丁
- `web/` 在线自签安装网站（导入证书 → 签名容器 → 安装到桌面）

## 开源组件

- zsign（MIT，https://github.com/zhlynn/zsign）签名引擎
- OpenSSL（Apache-2.0，krzyzanowskim/OpenSSL SPM 包）
- SWCompression（MIT）deb 解包
- SideSign（GPL-3.0，https://github.com/SideStore/SideSign）Apple ID 登录与开发者证书申请；本项目因此按 GPL-3.0 开源

只签自己有权签的 App。by hanzhenghang
