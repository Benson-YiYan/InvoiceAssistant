import SwiftUI

struct PersonalizationView: View {
    @ObservedObject var store: Store
    @LocalState private var recovery = false
    @AppStorage("ia.appearance") private var appearance = "跟随系统"
    @AppStorage("ia.tint") private var tint = "蓝色"
    @AppStorage("ia.bodySize") private var bodySize = 15.0
    @AppStorage("ia.startPage") private var startPage = WorkspacePage.assistant.rawValue
    @AppStorage("ia.enter") private var enter = false
    @AppStorage("ia.showChats") private var showChats = true
    @AppStorage("ia.assistantName") private var assistantName = ""
    @AppStorage("ia.userName") private var userName = ""
    @AppStorage("ia.language") private var language = "简体中文"
    @AppStorage("ia.style") private var style = "简明"
    @AppStorage("ia.historyTurns") private var history = 12
    @AppStorage("ia.autoWeb") private var web = false
    @AppStorage("ia.interfaceLanguage") private var uiLanguage = "zh-Hans"
    @AppStorage("ia.autoWorkspace") private var autoWorkspace = false
    @AppStorage("ia.compressHistory") private var compress = true
    @LocalState private var diagnostics = false
    @AppStorage("ia.includeOCR") private var ocr = true
    @AppStorage("ia.includeRules") private var rules = true
    @AppStorage("ia.includeMemory") private var memory = true
    @AppStorage("ia.approveMemory") private var approveMemory = true
    @AppStorage("ia.approveFile") private var approveFile = true
    @AppStorage("ia.approveClassification") private var approveClassification = true
    @AppStorage("ia.fileType") private var fileType = "按要求"
    @AppStorage("ia.reviewPrompt") private var reviewPrompt = ""
    @LocalState private var notes = false
    @LocalState private var workspace = false
    @LocalState private var help = false
    @LocalState private var tab = "外观与操作"
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("个性化设置").font(.title.bold())
                Spacer()
                Text("更改自动保存").foregroundStyle(.secondary).font(.callout)
                Button("使用指南", systemImage: "questionmark.circle") { help = true }
            }
            Picker("设置项目", selection: $tab) {
                ForEach(["外观与操作","小秘书","工具与审批"], id: \.self) { Text(invoiceText($0, uiLanguage)).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if tab == "外观与操作" { display }
                    else if tab == "小秘书" { assistant }
                    else { permissions }
                }.padding(.trailing, 5).padding(.bottom, 10)
            }
        }.padding(24).frame(maxWidth: 920).frame(maxWidth: .infinity, alignment: .leading)
            .textFieldStyle(.roundedBorder)
            .sheet(isPresented: $notes) { SecretaryNotesView() }
            .sheet(isPresented: $workspace) { SecretaryWorkspaceView(rows: []) }
            .sheet(isPresented: $help) { SecretaryHelpView() }
            .sheet(isPresented: $diagnostics) { InvoiceDiagnosticsView() }
            .sheet(isPresented: $recovery) { SecretaryDeletionRecoveryView(store: store) }
    }
    @ViewBuilder private var display: some View {
        WorkspaceCard("外观") {
            Picker("界面语言", selection: $uiLanguage) {
                Text(verbatim: "简体中文").tag("zh-Hans")
                Text(verbatim: "English").tag("en")
                Text(verbatim: "Español").tag("es")
                Text(verbatim: "Chinglish").tag("en-GB")
            }.pickerStyle(.segmented)
            Picker("显示模式", selection: $appearance) {
                ForEach(["跟随系统","浅色","深色"], id: \.self) { Text(invoiceText($0)).tag($0) }
            }.pickerStyle(.segmented)
            Picker("强调色", selection: $tint) {
                ForEach(["蓝色","青色","紫色","粉色","绿色","橙色"], id: \.self) { Text(invoiceText($0)).tag($0) }
            }.pickerStyle(.segmented)
            HStack {
                Text("正文字号")
                Slider(value: $bodySize, in: 13...20, step: 1)
                Text("\(Int(bodySize)) 磅").monospacedDigit().frame(width: 60)
            }
            Text("发票金额   ¥ 1,234.56").font(.system(size: bodySize)).monospacedDigit().foregroundStyle(Color.accentColor)
        }
        WorkspaceCard("启动和快捷键") {
            InvoiceStartupControls()
            Picker("启动时打开", selection: $startPage) {
                ForEach(WorkspacePage.allCases) { Text(invoiceText($0.rawValue)).tag($0.rawValue) }
            }
            Toggle("显示对话列表", isOn: $showChats)
            Toggle("按 Enter 发送，按 Shift + Enter 换行", isOn: $enter)
            Text("始终可用 ⌘ + Enter 发送。中文输入法选词时不会发送。").font(.callout).foregroundStyle(.secondary)
        }
        SecretaryNotificationSettings()
        WorkspaceCard("运行记录与诊断") {
            Button("查看运行记录与诊断", systemImage: "waveform.path.ecg") { diagnostics = true }
            Text("只记录处理阶段和计数。小秘书仅在你明确要求排查日志时读取摘要。").font(.callout).foregroundStyle(.secondary)
        }
        SecretaryUninstallSettings()
    }
    @ViewBuilder private var assistant: some View {
        WorkspaceCard("称呼和回复") {
            LabeledContent("怎么称呼你") { TextField("你", text: $userName) }
            LabeledContent("助手名称") { TextField("小秘书", text: $assistantName) }
            Picker("回复语言", selection: $language) {
                ForEach(["简体中文","繁體中文","English","Español","跟随提问语言"], id: \.self) { Text($0) }
            }
            Picker("回复风格", selection: $style) {
                ForEach(["简明","详细","正式","轻松","优先列清单"], id: \.self) { Text(invoiceText($0)).tag($0) }
            }.pickerStyle(.segmented)
            HStack {
                Button("记忆与指令", systemImage: "book") { notes = true }
                Toggle("引用长期记忆", isOn: $memory)
            }
            Stepper("带入最近 \(history) 条对话消息", value: $history, in: 0...40, step: 2)
            Toggle("在本机压缩更早的对话，保留上下文", isOn: $compress).disabled(history == 0)
            Text("设为 0 时只发送本轮消息。新的范围只限制票据列表，历史消息中可能仍有先前提到的票据。").font(.callout).foregroundStyle(.secondary)
        }
        WorkspaceCard("AI 复核提示词") {
            TextEditor(text: $reviewPrompt).font(.body).frame(minHeight: 110).border(.secondary.opacity(0.3))
            HStack {
                Text("补充工作台的复核要求，留空使用默认规则。").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("恢复默认") { reviewPrompt = "" }.disabled(reviewPrompt.isEmpty)
            }
        }
    }
    @ViewBuilder private var permissions: some View {
        WorkspaceCard("发送给小秘书的资料") {
            Toggle("聊天时附带所选发票的识别文字", isOn: $ocr)
            Toggle("附带报销规则", isOn: $rules)
            Toggle("允许按问题自动联网搜索、读取网页", isOn: $web)
            Toggle("自动从工作区查找相关资料", isOn: $autoWorkspace)
            Text("启用后，系统会根据问题挑选工作区文件，并将相关文字发送给所选 AI。本次指定「禁止引用工作区」时不会查找。").font(.callout).foregroundStyle(.secondary)
            Text("工作台的「AI 复核」需要读取票面，开始前可逐张勾选。聊天里「+」的本次指定优先。联网只使用当前输入中的查询或网址。附件和选中的工作区文件会提取文字发给 AI，不会自动加入发票库。").font(.callout).foregroundStyle(.secondary)
        }
        WorkspaceCard("需要你确认的操作") {
            Toggle("生成工作区文件", isOn: $approveFile)
            Toggle("添加长期记忆", isOn: $approveMemory)
            Toggle("应用发票分类建议", isOn: $approveClassification)
            SecretaryApprovalControls()
            Text("开启的项目每次先预览确认；关闭后，小秘书可按你的明确指令直接执行。编辑文件保留旧版，删除发票记录可恢复。").font(.callout).foregroundStyle(.secondary)
            Button("恢复小秘书删除的发票记录", systemImage: "arrow.uturn.backward") { recovery = true }
        }
        WorkspaceCard("生成文件") {
            Picker("默认格式", selection: $fileType) {
                ForEach(["按要求","Word (.docx)","Excel (.xlsx)","PowerPoint (.pptx)","PDF","Markdown","CSV","TXT"], id: \.self) { Text($0) }
            }
            Text(SecretaryFiles.root.path).textSelection(.enabled).font(.callout).foregroundStyle(.secondary)
            Button("管理工作区与保存位置", systemImage: "folder") { workspace = true }
        }
    }
}

func invoiceTint(_ name: String) -> Color {
    switch name { case "青色": .teal; case "紫色": .purple; case "粉色": .pink; case "绿色": .green; case "橙色": .orange; default: .blue }
}

struct SecretaryNotesView: View {
    @Environment(\.dismiss) private var dismiss
    @LocalState private var memo = ""
    @LocalState private var prompt = ""
    @LocalState private var original: SecretaryNotes.Notes?
    @LocalState private var warning = ""
    @LocalState private var restoring = false
    @LocalState private var section = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("记忆与指令").font(.title2.bold())
            Picker("内容", selection: $section) {
                Text("长期记忆").tag(0)
                Text("自定义指令").tag(1)
            }.pickerStyle(.segmented).labelsHidden()
            Text(section == 0 ? "可以记录常用称呼、报销偏好和常用项目。请勿填写密码、密钥等敏感信息。" : "例如，先列各费用类别的张数和金额，再单独列需要确认的票据。")
                .foregroundStyle(.secondary).font(.callout)
            TextEditor(text: section == 0 ? $memo : $prompt).font(.body).border(.secondary.opacity(0.3))
            if !warning.isEmpty { Text(warning).font(.callout).foregroundStyle(.orange) }
            HStack {
                Button("重新载入") { load() }
                Text(verbatim: "\(section == 0 ? "memory.md" : "agent.md") · \((section == 0 ? memo : prompt).count) / 32000").foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { if original == nil { restoring = true } else { save() } }
                    .disabled(memo.count > SecretaryNotes.limit || prompt.count > SecretaryNotes.limit).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 660, height: 460).onAppear { load() }
        .alert("新建记忆和指令文件？", isPresented: $restoring) {
            Button("新建并使用") { save() }
            Button("取消", role: .cancel) {}
        } message: { Text("旧文件无法读取。新建后会使用当前编辑内容，原来的文件不会被覆盖。") }
    }
    private func load() {
        do {
            let pair = try SecretaryNotes.read()
            original = pair; memo = pair.memory; prompt = pair.instructions
            warning = pair.trusted ? "" : "文件在外部被修改，当前已停用。请检查记忆和指令后再保存。"
        } catch {
            original = nil
            warning = "无法读取记忆和指令。请检查工作区，或确认后另存为新文件。"
        }
    }
    private func save() {
        do {
            try SecretaryNotes.save(.init(memory: memo, instructions: prompt), replacing: original)
            InvoiceLog.record("memory.saved")
            dismiss()
        } catch { warning = error.localizedDescription }
    }
}
