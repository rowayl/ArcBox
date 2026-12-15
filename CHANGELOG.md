# 更新日志

本项目遵循 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.0.0/) 规范，版本号遵循 [语义化版本](https://semver.org/lang/zh-CN/)。

## [Unreleased]

### Changed

- ZIP 创建改为「暂存目录 + `zip -X`」：保留符号链接与 `.app` / `.framework` 包结构，避免 macOS 扩展属性导致打包报错；多选跨目录文件不再受公共祖先路径失效影响。
- 重建项目结构：`Sources/` 按 `App` / `Models` / `Archive` / `UI` 分模块；构建脚本递归收集源文件。
- 构建产物默认输出到 `dist/`，可通过 `OUTPUT_DIR` 覆盖；构建脚本支持 `ARCHS` 多架构与版本号注入。
- Info.plist 抽离为模板 `scripts/Info.plist.template`。

### Fixed

- 压缩 `.app` 等 macOS 包时报错的问题。
- 子进程空 stdin 管道写端未关闭导致外部工具等待密码输入挂死的问题。

### Added

- 开源仓库文档：LICENSE、CONTRIBUTING、CODE_OF_CONDUCT、SECURITY、Issue / PR 模板。
- `docs/` 项目展示页。

## [1.0.0] - 2026-10-06

### Added

- 原生 ZIP 中央目录解析与 libcompression 流式解压、CRC32 校验。
- 7z / RAR / TAR 家族 / gzip / bzip2 / xz / zstd / ISO 格式支持。
- 新建、添加、删除、重命名、完整性测试、包内搜索、属性查看。
- ZIP / 7z 密码设置、修改与移除。
- 拖拽导出（原始文件名还原）、引擎管理面板。
- 绝对路径栏与包内层级导航。
