# ArcBox

macOS 原生压缩包查看与管理工具。专注「打开并查看压缩包」这一核心体验，交互对齐 WinRAR，零第三方依赖。

- 平台：macOS 14.0+
- 技术栈：Swift 6 · SwiftUI · AppKit
- 依赖：无第三方库；非 ZIP 格式由系统 `bsdtar` 或可选安装的 `7zz` 提供

## 功能特性

- **秒开浏览**：ZIP 走原生中央目录解析，不解压任何数据即可浏览整包，大包同样秒开
- **多格式支持**：ZIP、7z、RAR、TAR 家族（gz / bz2 / xz / zst）、单流压缩（gz / bz2 / xz / zst）、ISO
- **读写能力**：ZIP 与 7z 支持新建、添加、删除、重命名；其余格式只读
- **密码管理**：为 ZIP / 7z 设置、修改、移除密码；打开加密包与解压时按需提示输入密码
- **拖拽导出**：把包内文件拖到访达，完整还原原始文件名与扩展名
- **完整性校验**：CRC32 逐条校验，定位损坏条目
- **包内搜索**：按名称快速筛选条目
- **引擎管理**：自动探测外部引擎，给出安装 / 卸载命令，缺失时明确提示

## 格式支持

| 格式 | 读取 | 写入 | 引擎 |
| --- | --- | --- | --- |
| ZIP（`.zip` / `.zipx` / `.cbz` / `.apk` / `.jar` / `.whl`） | ✅ | ✅ | 内置解析 + 系统 `zip` / `unzip`（加密条目） |
| 7z | ✅ | ✅ | `7zz` |
| RAR | ✅ | ❌ 只读 | `7zz`（缺失时回退 `unrar`） |
| TAR | ✅ | ❌ 只读 | 系统 `bsdtar`（回退 `7zz`） |
| TAR.GZ（`.tgz`） | ✅ | ❌ 只读 | 系统 `bsdtar`（回退 `7zz`） |
| TAR.BZ2（`.tbz2` / `.tbz`） | ✅ | ❌ 只读 | 系统 `bsdtar`（回退 `7zz`） |
| TAR.XZ（`.txz`） | ✅ | ❌ 只读 | 系统 `bsdtar`（回退 `7zz`） |
| TAR.ZST（`.tzst`） | ✅ | ❌ 只读 | 系统 `bsdtar`（回退 `7zz`） |
| GZIP（`.gz`） | ✅ | ❌ 只读 | 系统 `bsdtar`（回退 `7zz`） |
| BZIP2（`.bz2`） | ✅ | ❌ 只读 | 系统 `bsdtar`（回退 `7zz`） |
| XZ（`.xz`） | ✅ | ❌ 只读 | `7zz` |
| ZSTD（`.zst`） | ✅ | ❌ 只读 | `7zz` |
| ISO | ✅ | ❌ 只读 | `7zz` |

> 格式识别优先按扩展名，未命中再按魔数兜底。RAR 仅支持浏览与解压。

## 快速开始

### 环境要求

- macOS 14.0+，Apple Silicon 或 Intel
- Swift 6 工具链（Xcode 或 Command Line Tools）

### 构建

```bash
bash build.sh
# 产物：dist/ArcBox.app
```

可选环境变量：

| 变量 | 说明 | 默认 |
| --- | --- | --- |
| `OUTPUT_DIR` | 产物输出目录（例如 `~/Desktop`） | `./dist` |
| `ARCHS` | 目标架构，设为 `"arm64 x86_64"` 生成通用二进制 | 当前架构 |
| `ARCBOX_VERSION` | `CFBundleShortVersionString` | `1.0.0` |
| `ARCBOX_BUILD_NUMBER` | `CFBundleVersion` | `1` |

### 运行

```bash
open dist/ArcBox.app
```

### 外部引擎（可选）

| 引擎 | 用途 | 安装 |
| --- | --- | --- |
| `7zz` | 7z / RAR / XZ / ZSTD / ISO 及 tar 家族兜底 | `brew install sevenzip` |
| `bsdtar` | tar 家族与单流 gz / bz2 | 系统自带 |

应用内「引擎」面板可查看检测状态并复制安装 / 卸载命令。

## 项目结构

```
ArcBox/
├── build.sh                   一键构建（图标 → 编译 → 打包 → 签名）
├── docs/                      项目展示页（GitHub Pages 源目录）
├── scripts/
│   ├── GenerateIcon.swift     CoreGraphics 动态绘制 ICNS 图标
│   └── Info.plist.template    Info.plist 模板
└── Sources/
    ├── App/
    │   ├── ArcBoxApp.swift    应用入口与生命周期
    │   └── AppState.swift     主状态与全部业务操作
    ├── Models/
    │   └── Models.swift       格式 / 条目 / 行模型 / 错误定义
    ├── Archive/
    │   ├── ArchiveService.swift  门面：打开 / 解压 / 新增 / 删除 / 重命名 / 新建 / 测试 / 密码
    │   ├── ExternalTools.swift   引擎探测、格式识别、7z / RAR / 通用只读引擎
    │   ├── ZipCatalog.swift      ZIP 中央目录原生解析（ZIP64、CP437、加密位）
    │   └── ZipExtractor.swift    libcompression 流式 inflate + CRC32 校验 + 完整性测试
    └── UI/
        ├── ContentView.swift     工具栏 / 路径栏 / 主视图 / 状态栏 / 新建向导 / 属性 / 引擎面板
        ├── EntryTable.swift      AppKit NSTableView：多列、排序、右键菜单、拖拽
        ├── Dialogs.swift         原生面板与告警封装
        └── FilePromiseDrag.swift NSFilePromiseProvider 拖拽导出
```

模块依赖方向：`App → UI → Archive → Models`，编译为单一模块，各层之间无循环依赖。

## 核心实现

### 打开与浏览

ZIP 读取 EOCD → 定位中央目录 → 遍历条目，取名称、原始 / 压缩大小、CRC32、算法、DOS 时间戳与加密标志位。全过程不解压数据，目录结构由条目路径推导，逐层浏览。

### 拖拽导出

`NSFilePromiseProvider.delegate` 为 weak 引用，代理对象由 `provider.userInfo` 与静态强引用池共同持有；`fileNameForType` 返回条目原始名称；落盘先解压到隔离暂存区，再原子移动到目标 URL。

### 密码

设置 / 移除密码通过「解压到暂存目录 → 用新密码重写归档 → 原子替换」实现；ZIP 使用 `zip -P`，7z 使用 `-p` 并开启头部加密（`-mhe=on`）。

### 异常提示

| 场景 | 行为 |
| --- | --- |
| 不支持的格式 | 显示魔数判定结果与当前支持范围 |
| 加密压缩包 | 打开时标记「已加密」；解压 / 打开时弹原生密码框，失败可重试 3 次 |
| 文件损坏 | 解压时 CRC32 校验失败即报错并指出文件名；「测试」全量校验并列出损坏条目 |
| 缺少引擎 | 给出 `brew install sevenzip` 等具体命令 |
| 只读格式写入 | 明确提示只读 |

子进程统一使用空 `standardInput` 管道并关闭写端，避免要求交互输入的工具挂死。

## 常见问题

- **提示缺少 7z 引擎**：执行 `brew install sevenzip`，然后在「引擎」面板点「重新检测」。
- **构建时报 `SwiftUIMacros.StateMacro could not be found`**：说明当前 Command Line Tools 缺少 SwiftUI 宏插件，请安装完整 Xcode 或使用自带完整工具链的 Swift 环境。

## 贡献

欢迎提交 Issue 与 Pull Request，详见 [CONTRIBUTING.md](CONTRIBUTING.md)。参与本项目即表示同意遵守 [行为准则](CODE_OF_CONDUCT.md)。

## 许可证

MIT License，见 [LICENSE](LICENSE)。
