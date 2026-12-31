# 发票小秘书 InvoiceAssistant

仓库同时保存 macOS 原生版和 Windows 版。

## macOS 2.1.0（Apple 芯片）

- 原生 SwiftUI 应用，采用邮件小秘书的工作区侧栏与设置卡片风格。
- 默认进入“小秘书”聊天工作区，支持保存和切换历史对话、连续追问、停止请求，当前文件夹或选中发票作为聊天范围。
- 聊天可核对金额和重复票据、提出逐票分类建议，并通过对话中的操作按钮生成支付证明单或打印排版、打开逐笔核对。分类建议先预览和勾选，应用时校验票据是否发生变化。
- 本机识别 PDF、PNG、JPG/JPEG、DOC、DOCX 中的发票文字，提取销售方、日期、票号、金额，并按办公费、业务推广费、业务招待费、差旅费、交通费用初分。
- 按票号、文件路径和文件 SHA-256 查重；支付证明单另检查重复票号。
- 保留旧版原生应用的发票记录。第一次打开时只迁移副本：原分类归入“旧版分类（保留）”，新票据按 5 类归入新文件夹。
- 发票文件夹支持分层新建、移动和删除；⌘ 多选后合计选中金额，支持搜索、类别筛选、原件预览、编辑及手工登记缺票。
- “逐笔核对”按金额和日期查找票据并标记已核对。
- “报销规则”可导入 TXT、PDF、PPTX 并保存，供聊天和 AI 复核参考。聊天在点击发送时调用，批量 AI 复核在用户确认票据清单后调用，支持兼容 OpenAI Chat Completions 的 API、已安装的 Codex CLI 和 DeepSeek Harness。
- 导出支付证明单 PDF、A4 双票排版 PDF 和明细 CSV。支付证明单按费用类别汇总，人民币大写与小写合计由整数“分”计算，签名栏留空。
- “检查更新”从公开 GitHub Releases 查找比当前版本新的 Apple 芯片 `.pkg`，下载后校验 GitHub 提供的 SHA-256 摘要并打开安装器。

### 使用边界

- 自动分类是初分。票面无法判断的事项进入“待分类”，法规扣除比例、实际用途、报销资格、发票真伪及是否已报销由经办人和财务确认。
- 金额识别失败会显示“待补金额”，必须人工补录后才能导出支付证明单。
- Word 文件可识别文字并参与整理；粘贴排版需要 PDF 或可读取的图片原件。受密码、打印权限或损坏影响的 PDF 会明确报错。
- DeepSeek Harness 使用其已安装版本的 `headless --json` 接口，复用已配置的 Harness 凭据；若本机 Harness 尚未保存模型凭据，应用会提示先在 Harness 中配置。API 方式在应用内单独保存密钥；Codex 复用本机登录状态。
- 默认分类规则是办公整理的初分约定，不代替税务或财务意见。

### 数据位置与构建

新版数据保存在 `~/Library/Application Support/invoice-sorter/workspace-v2.json`。旧版 `records.json`、`folders.json`、账本原文件和原发票不被新版改写。删除应用内记录只删除新版账本记录，不删除原件。

`.github/workflows/mac.yml` 在 GitHub 托管的 macOS 构建机运行单元测试、编译并生成 Apple 芯片 `.pkg`。安装包包含临时签名的原生应用，没有 Developer ID 签名及 Apple 公证，首次从网络下载可能触发 Gatekeeper 提示。

本机重新构建：

```bash
cd macos
swift test --package-path native
bash native/build-pkg.sh
```

## Windows

Windows 版本采用 WinUI 3 和 Windows App SDK 2.6.5。最低支持 Windows 10 1809，推荐 Windows 11。

- WinUI 3 原生工作台，支持调整窗口大小。
- 文件夹树、费用类别目录、分层新建与删除。
- 多选发票、金额与类别编辑、合计、CSV 导出、删除归档记录。
- PDF、DOCX、PNG、JPG/JPEG 导入；使用 Windows OCR 识别 PDF 页面和图片。
- 首次启动时读取旧版 Windows Electron 数据目录 `%APPDATA%\invoice-sorter`，原目录不修改；原生版数据保存在 `%LOCALAPPDATA%\InvoiceAssistant`。
- `.doc` 暂需 Microsoft Word 转存为 `.docx` 后导入。
- Windows 版目前尚未接入 AI API/Codex/DeepSeek Harness 和 GitHub 应用内更新。

### Windows 本机构建

需要 Windows 10/11、.NET 10 SDK 和 Inno Setup 6：

```powershell
dotnet publish InvoiceAssistant.WinUI/InvoiceAssistant.WinUI.csproj -c Release -r win-x64 --self-contained true -p:WindowsAppSDKSelfContained=true
& "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe" installer/InvoiceAssistant.iss
```

`.github/workflows/windows-build.yml` 在 GitHub 托管的 `windows-2022` runner 上构建独立的 x64 `.exe` 安装程序。
