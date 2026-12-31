# 发票小秘书 InvoiceAssistant

仓库同时保存 macOS 原生版和 Windows 版。

## macOS 2.4.0（Apple 芯片）

- 多个收票来源各自保存开关、间隔、扫描基线和最近检查时间；手动补扫先预览并勾选。
- 分别设置编辑、移动、建目录、删除文件、复制原件、改设置、改规则、分组和删除记录是否需要确认。默认全部确认；关闭后仅按用户明确指令执行，目标变化仍会拦截。
- 小秘书可调整工作台显示分组、删除当前范围的发票记录；删除原件不在此操作范围。删除记录会保存本机恢复批次，可在个性化设置恢复，恢复前再次检查重复。
- Codex、DeepSeek Harness 单独统计成功调用和实际提供的 Token，未提供则标记未知；首次指南和菜单栏可重新打开。
- 更新支持暂停或中断后的本机续传检查点、GitHub 官方资产接口回退和安装结果提示；安装包仍须通过大小与 SHA-256 校验。

- 小秘书支持流式回答、Markdown 表格和代码、长对话分页及本地历史压缩；切换对话保留草稿，后台完成后可继续查看。
- 支持工作区文件夹管理、移动与编辑文本，修改保留副本；聊天可以提出文件操作、设置和归档规则变更，确认时再次核对目标。
- 工作台新增组合筛选、多层分组、归档报告、可试跑的归档规则、自动收票及历史候选预览，批量识别和复核可以停止并查看失败明细。
- 新增界面语言、菜单栏、登录启动、诊断摘要、余额查询、可选清理卸载，以及应用内更新进度、校验和系统安装器入口。API 密钥按服务地址分别保存。
- Excel 导出包含明细、分类汇总和有票据的分类工作表。长期记忆与指令可编辑，外部修改需要重新确认。

- 原生 SwiftUI 应用，采用邮件小秘书的工作区侧栏与设置卡片风格。
- 默认进入“小秘书”聊天工作区，可切换、搜索、重命名和删除历史对话，连续追问、停止请求。切换对话时保留本次打开应用期间的草稿。
- 输入框的「+」可以跟随工作台、选文件夹（含子目录）、选全部发票或不引用发票，再按日期、票号等搜索勾选具体发票。可上传或拖入附件，按问题查找工作区文件，预览并选择要引用的文件。
- 每次提问可分别指定联网搜索、引用工作区、生成文件、更新记忆为“未指定 / 必须 / 禁止”。默认关闭自动联网。生成工作区文件、添加记忆、应用分类建议默认需要确认，也可在个性化设置中分别调整。
- 工作区可以生成、预览和另存 Word、Excel、PowerPoint、PDF、Markdown、CSV 和 TXT，重名不会覆盖。发票明细 Excel 由本机按选票计算，保留票号前导零。
- 个性化设置涵盖外观、强调色、字号、启动页、发送快捷键、通知与免打扰、称呼、回复语言和风格、历史长度、记忆与指令、复核提示词、审批及默认文件格式。提供使用指南和仅将应用移至废纸篓的卸载入口。
- 聊天可核对金额和重复票据、提出逐票分类建议，并通过对话中的操作按钮生成支付证明单或打印排版、打开逐笔核对。分类建议先预览和勾选，应用时校验票据是否发生变化。
- 本机识别 PDF、PNG、JPG/JPEG、DOC、DOCX 中的发票文字，提取销售方、日期、票号、金额，并按办公费、业务推广费、业务招待费、差旅费、交通费用初分。
- 按票号、文件路径和文件 SHA-256 查重；支付证明单另检查重复票号。
- 保留旧版原生应用的发票记录。第一次打开时只迁移副本：原分类归入“旧版分类（保留）”，新票据按 5 类归入新文件夹。
- 发票文件夹支持分层新建、移动和删除；支持 ⌘ / ⇧ 多选，或右键「多选」后勾选、全选和反选。可查看所选分组小计，批量移动、核对、导出、问小秘书或确认删除。另有搜索、类别筛选、原件预览、编辑及手工登记缺票。
- “逐笔核对”按金额和日期查找票据并标记已核对。
- “报销规则”可导入 TXT、PDF、PPTX 并保存，供聊天和 AI 复核参考。聊天在点击发送时调用，批量 AI 复核在用户确认票据清单后调用，支持兼容 OpenAI Chat Completions 的 API、已安装的 Codex CLI 和 DeepSeek Harness。
- 导出支付证明单 PDF、A4 双票排版 PDF 和明细 CSV。支付证明单按费用类别汇总，人民币大写与小写合计由整数“分”计算，签名栏留空。
- “检查更新”从公开 GitHub Releases 查找比当前版本新的 Apple 芯片 `.pkg`，下载后校验 GitHub 提供的 SHA-256 摘要并打开安装器。

### 使用边界

- 自动分类是初分。票面无法判断的事项进入“待分类”，法规扣除比例、实际用途、报销资格、发票真伪及是否已报销由经办人和财务确认。
- 金额识别失败会显示“待补金额”，必须人工补录后才能导出支付证明单。
- Word 文件可识别文字并参与整理；粘贴排版需要 PDF 或可读取的图片原件。受密码、打印权限或损坏影响的 PDF 会明确报错。
- DeepSeek Harness 使用其已安装版本的 `headless --json` 接口，复用已配置的 Harness 凭据；若本机 Harness 尚未保存模型凭据，应用会提示先在 Harness 中配置。API 方式在应用内单独保存密钥；Codex 复用本机登录状态。
- 聊天会把本轮所选发票资料、附件和引用文件提取的文字，以及设置允许的识别文字、报销规则、记忆和历史发给所选服务。切换选票不会清除对话历史；需隔离不同批次时请新建对话。附件不会自动加入发票库。联网搜索只从本轮输入提取查询词或公开网址，请勿在查询内容中填写隐私信息。
- 默认分类规则是办公整理的初分约定，不代替税务或财务意见。

### 数据位置与构建

新版数据保存在 `~/Library/Application Support/invoice-sorter/workspace-v2.json`。旧版 `records.json`、`folders.json`、账本原文件和原发票不被新版改写。删除应用内记录只删除新版账本记录，不删除原件。

对话另存于上述目录的 `assistant-conversations.json`。工作区默认为 `~/Documents/CodexMade/发票小秘书工作区`，可以在应用内更改位置。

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
