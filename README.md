# OrcaNext

不需配对的 iPhone AI 客户端。参考 orca-ios 的使用方式自写实现，不需要 Mac、不需要配对码。

## 功能

- 直连 OpenAI 兼容接口聊天，流式回复
- 接口地址、模型自己填，密钥只存本机钥匙串
- 多会话，本机保存
- 本机工作区文件：新建、编辑、保存
- 本机终端：`help`、`ls`、`cat`、`echo`、`pwd`、`date`、`clear`
- 首次须知弹窗，设置里可重看

## 说明

没有 Mac 配对就没有 Mac 上的终端和文件；本机终端只操作 App 沙盒工作区。聊天走你自己填的接口。

## 构建

GitHub Actions 自动构建未签名 IPA。本地需要 XcodeGen：

```bash
xcodegen generate
open OrcaNext.xcodeproj
```

MIT License
