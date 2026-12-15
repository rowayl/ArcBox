# 贡献指南

感谢愿意为 ArcBox 做出贡献。请先阅读以下约定，有助于你的改动被快速接受。

## 提交 Issue

- Bug 反馈请注明 macOS 版本、芯片架构（Apple Silicon / Intel）、复现步骤、预期与实际行为，以及完整的错误提示文本。
- 功能建议请说明使用场景与期望效果。
- 涉及具体压缩包时，请提供最小可复现样例（注意脱敏）。

## 开发环境

- macOS 14.0+
- Swift 6 工具链（Xcode 或完整 Swift 工具链；Command Line Tools 可能缺少 SwiftUI 宏插件）
- 外部引擎（可选）：`brew install sevenzip`

## 本地构建

```bash
bash build.sh              # 产物：dist/ArcBox.app
open dist/ArcBox.app
```

## 代码组织

```
Sources/
├── App/       应用入口与全局状态
├── Models/    数据模型与错误定义
├── Archive/   归档解析、引擎与业务服务
└── UI/        界面与交互
```

- 依赖方向为 `App → UI → Archive → Models`，请勿引入反向依赖。
- 所有源文件由 `build.sh` 递归收集，新增 `.swift` 文件无需修改构建脚本。
- 新增格式支持时，请同步更新 `ArchiveFormat`、`FormatDetector` 与 README 的格式支持表。

## 代码风格

- 遵循 Swift 官方风格，4 空格缩进。
- 面向用户的文案统一使用简体中文。
- 注释解释「为什么」而非「是什么」，关键陷阱需写明原因。
- 不要引入第三方依赖；新增外部命令调用时，必须设置空 `standardInput` 并关闭写端，避免子进程挂死。

## 提交 Pull Request

1. Fork 仓库并从 `main` 创建分支，例如 `feat/format-rar-write`、`fix/zip-password`。
2. 提交信息建议采用约定式提交：`feat:`、`fix:`、`docs:`、`refactor:`、`chore:`。
3. 确保 `bash build.sh` 可以成功构建，且不破坏既有功能。
4. 在 PR 描述中说明改动目的、影响范围与验证方式，关联相关 Issue。
5. 一次 PR 聚焦一个主题，避免混入无关改动。

## 验证清单

- [ ] `bash build.sh` 构建成功
- [ ] 手动验证受影响的格式 / 操作路径
- [ ] 更新 README 或 CHANGELOG（如涉及用户可见变更）
