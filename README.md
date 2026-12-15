# ArcBox

ArcBox 是一款面向 macOS 的原生压缩包查看与管理工具，使用 Swift 6、SwiftUI 与 AppKit 开发。程序以浏览压缩包内容为主要用途，界面布局与操作方式参考 WinRAR 的经典设计，不引入任何第三方库。

- 支持系统：macOS 14.0 及以上
- 开发语言：Swift 6
- 界面框架：SwiftUI 与 AppKit
- 外部依赖：无第三方库；非 ZIP 格式的读取依赖系统自带的 `bsdtar` 或可选安装的 `7zz`

## 功能

- **快速浏览**：ZIP 格式直接解析中央目录，无需解压数据即可列出全部条目，压缩包体积不影响打开速度。
- **多格式读取**：支持 ZIP、7z、RAR、TAR 及其压缩变体（gz、bz2、xz、zst）、单流压缩文件（gz、bz2、xz、zst）以及 ISO 镜像。
- **写入操作**：ZIP 与 7z 格式支持新建、添加、删除和重命名条目，其余格式仅支持读取。
- **密码管理**：支持为 ZIP 与 7z 压缩包设置、修改和移除密码；打开加密压缩包或解压加密条目时提示输入密码。
- **拖拽导出**：可将包内文件直接拖拽至访达，导出后保留原始文件名与扩展名。
- **完整性校验**：解压时逐条进行 CRC32 校验，可定位损坏的条目。
- **条目搜索**：支持按名称筛选压缩包内的条目。
- **引擎管理**：自动检测外部引擎的可用状态，提供对应的安装与卸载命令，引擎缺失时给出明确提示。

## 格式支持

| 格式 | 扩展名 | 读取 | 写入 | 引擎 |
| --- | --- | --- | --- | --- |
| ZIP | `.zip` `.zipx` `.cbz` `.apk` `.jar` `.whl` | 支持 | 支持 | 内置解析；加密条目使用系统 `zip` / `unzip` |
| 7z | `.7z` | 支持 | 支持 | `7zz` |
| RAR | `.rar` | 支持 | 仅读取 | `7zz`，缺失时回退 `unrar` |
| TAR | `.tar` | 支持 | 仅读取 | 系统 `bsdtar`，缺失时回退 `7zz` |
| TAR.GZ | `.tar.gz` `.tgz` | 支持 | 仅读取 | 系统 `bsdtar`，缺失时回退 `7zz` |
| TAR.BZ2 | `.tar.bz2` `.tbz2` `.tbz` | 支持 | 仅读取 | 系统 `bsdtar`，缺失时回退 `7zz` |
| TAR.XZ | `.tar.xz` `.txz` | 支持 | 仅读取 | 系统 `bsdtar`，缺失时回退 `7zz` |
| TAR.ZST | `.tar.zst` `.tzst` | 支持 | 仅读取 | 系统 `bsdtar`，缺失时回退 `7zz` |
| GZIP | `.gz` | 支持 | 仅读取 | 系统 `bsdtar`，缺失时回退 `7zz` |
| BZIP2 | `.bz2` | 支持 | 仅读取 | 系统 `bsdtar`，缺失时回退 `7zz` |
| XZ | `.xz` | 支持 | 仅读取 | `7zz` |
| ZSTD | `.zst` | 支持 | 仅读取 | `7zz` |
| ISO | `.iso` | 支持 | 仅读取 | `7zz` |

格式识别以扩展名为准，扩展名无法判断时依据文件头魔数确定。RAR 格式仅支持浏览与解压，不支持写入。

## 快速开始

### 环境要求

- macOS 14.0 及以上，支持 Apple Silicon 与 Intel 处理器
- Swift 6 工具链（Xcode 或 Command Line Tools）

### 构建

```bash
bash build.sh
# 输出：dist/ArcBox.app
```

脚本会依次生成应用图标、按架构编译源码、组装应用包并完成签名。可通过以下环境变量调整构建行为：

| 变量 | 说明 | 默认值 |
| --- | --- | --- |
| `OUTPUT_DIR` | 产物输出目录，例如 `~/Desktop` | `./dist` |
| `ARCHS` | 目标架构，设为 `"arm64 x86_64"` 时生成通用二进制 | 当前机器架构 |
| `ARCBOX_VERSION` | `CFBundleShortVersionString` | `1.0.0` |
| `ARCBOX_BUILD_NUMBER` | `CFBundleVersion` | `1` |

### 运行

```bash
open dist/ArcBox.app
```

### 外部引擎

| 引擎 | 用途 | 安装方式 |
| --- | --- | --- |
| `7zz` | 7z、RAR、XZ、ZSTD、ISO 以及 tar 系列的备用引擎 | `brew install sevenzip` |
| `bsdtar` | tar 系列与单流 gz、bz2 | 系统自带 |

在应用内的「引擎」面板中可以查看各引擎的检测状态，并复制安装或卸载命令。

## 项目结构

```
ArcBox/
├── build.sh                   构建脚本（图标生成、编译、打包、签名）
├── docs/                      项目主页（GitHub Pages 发布目录）
├── scripts/
│   ├── GenerateIcon.swift     使用 CoreGraphics 绘制 ICNS 图标
│   └── Info.plist.template    Info.plist 模板
└── Sources/
    ├── App/
    │   ├── ArcBoxApp.swift    应用入口与生命周期
    │   └── AppState.swift     主状态与业务操作调度
    ├── Models/
    │   └── Models.swift       格式、条目、行模型与错误定义
    ├── Archive/
    │   ├── ArchiveService.swift  服务门面：打开、解压、添加、删除、重命名、新建、测试与密码
    │   ├── ExternalTools.swift   引擎检测、格式识别，以及 7z、RAR 和通用只读引擎
    │   ├── ZipCatalog.swift      ZIP 中央目录解析（支持 ZIP64、CP437 与加密标志位）
    │   └── ZipExtractor.swift    libcompression 流式解压、CRC32 校验与完整性测试
    └── UI/
        ├── ContentView.swift     工具栏、路径栏、主视图、状态栏、新建向导、属性与引擎面板
        ├── EntryTable.swift      AppKit NSTableView 实现：多列、排序、右键菜单与拖拽
        ├── Dialogs.swift         系统面板与提示框封装
        └── FilePromiseDrag.swift NSFilePromiseProvider 拖拽导出
```

模块依赖方向为 `App → UI → Archive → Models`。项目编译为单一模块，各层之间不存在循环依赖。

## 实现说明

### 打开与浏览

读取 ZIP 时，程序从 EOCD 记录定位中央目录并遍历条目，提取名称、原始大小与压缩后大小、CRC32、压缩算法、DOS 时间戳及加密标志位。整个过程不涉及数据解压；目录层级由条目路径推导，支持逐层浏览。

### 拖拽导出

`NSFilePromiseProvider.delegate` 为弱引用，因此代理对象由 `provider.userInfo` 与静态强引用池共同持有。`fileNameForType` 返回条目的原始文件名。文件写入前先解压至隔离的暂存目录，再原子移动至目标位置。

### 密码

设置或移除密码时，程序先将压缩包解压至暂存目录，再以新的密码参数重新打包，最后原子替换原文件。ZIP 使用 `zip -P`，7z 使用 `-p` 并启用头部加密（`-mhe=on`）。

### 异常处理

| 场景 | 处理方式 |
| --- | --- |
| 不支持的格式 | 显示魔数判定结果及当前支持的格式范围 |
| 加密压缩包 | 打开时标记为「已加密」；解压或打开时弹出系统密码框，输入错误可重试 3 次 |
| 文件损坏 | 解压时 CRC32 校验失败即报错并指出文件名；「测试」功能执行全量校验并列出损坏条目 |
| 缺少引擎 | 给出 `brew install sevenzip` 等具体命令 |
| 对只读格式执行写入 | 提示该格式为只读，不执行操作 |

所有子进程的标准输入均重定向至空管道，并在启动后关闭写端，避免需要交互输入的工具因等待输入而阻塞。

## 常见问题

- **提示缺少 7z 引擎**：执行 `brew install sevenzip`，随后在「引擎」面板点击「重新检测」。
- **构建时报错 `SwiftUIMacros.StateMacro could not be found`**：当前 Command Line Tools 缺少 SwiftUI 宏插件，请安装完整版 Xcode，或改用包含完整工具链的 Swift 环境。

## 参与贡献

欢迎提交 Issue 与 Pull Request，具体要求见 [CONTRIBUTING.md](CONTRIBUTING.md)。参与本项目即表示同意遵守 [行为准则](CODE_OF_CONDUCT.md)。

## 许可证

本项目采用 MIT License，详见 [LICENSE](LICENSE)。
