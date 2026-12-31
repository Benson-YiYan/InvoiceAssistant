import SwiftUI
import PDFKit
import QuickLookUI
import UniformTypeIdentifiers

@main @MainActor struct InvoiceApp: App {
 @NSApplicationDelegateAdaptor(InvoiceLifecycleDelegate.self) private var lifecycleDelegate
 @StateObject private var store: Store
 @AppStorage("ia.menuBar") private var showMenu = false
 @AppStorage("ia.interfaceLanguage") private var language = "zh-Hans"
 init() {
    InvoiceUpdateRelaunch.runIfNeeded()
    if !invoiceLaunchCheck { SecretaryNotifications.install() }
    _store = StateObject(wrappedValue: Store(startMonitoring: !invoiceLaunchCheck))
 }
 var body: some Scene {
    Window("发票小秘书", id: "main") {
        Desktop(s: store).frame(minWidth: 980, minHeight: 620)
            .invoiceOnboarding()
            .environment(\.locale, Locale(identifier: language))
            .allowsHitTesting(!invoiceLaunchCheck)
            .task {
                guard !invoiceLaunchCheck else { return }
                InvoiceLog.record("app.started", detail: "count=\(store.book.rows.count)")
                InvoiceUpdater.shared.start()
            }
    }.defaultSize(width: 1260, height: 800)
     .commands { InvoiceCommands(language: language) }
    MenuBarExtra("发票小秘书", systemImage: "doc.text.magnifyingglass", isInserted: invoiceMenuInsertionBinding(
        Binding(get: { invoiceLaunchCheck ? false : showMenu }, set: { if !invoiceLaunchCheck { showMenu = $0 } })
    )) {
        InvoiceMenu(store: store).environment(\.locale, Locale(identifier: language))
    }
 }
}
struct Preview:NSViewRepresentable {
 let path:String
 func makeNSView(context:Context)->QLPreviewView{QLPreviewView(frame:.zero,style:.normal)!}
 func updateNSView(_ v:QLPreviewView,context:Context){v.previewItem=URL(fileURLWithPath:path) as NSURL}
}
@MainActor struct Desktop:View {
 @ObservedObject var s: Store
 init(s: Store? = nil) { self.s = s ?? Store() }
 @LocalState var page:WorkspacePage? = WorkspacePage(rawValue: UserDefaults.standard.string(forKey:"ia.startPage") ?? "") ?? .assistant
 @LocalState var askRequest = UUID()
 @AppStorage("ia.appearance") var appearance = "跟随系统"
 @AppStorage("ia.tint") var tint = "蓝色"
 @AppStorage("ia.bodySize") var bodySize = 15.0
 func askSecretary() { askRequest = UUID(); page = .assistant }
 @LocalState var folders:Set<String>=["root"]
 @LocalState var selection=Set<String>()
 @LocalState var filter="全部"
 @LocalState var search=""
 @LocalState var filters = InvoiceFilter()
 @LocalState var groupPath = [String]()
 @AppStorage("ia.workbench.groupLevels") var groupRaw = ""
 @LocalState var workPanel: WorkbenchPanel?
 @LocalState var ruleTab: WorkbenchRulesTab = .reference
 @LocalState var referenceDraft: String?
 @LocalState var editor:Invoice?
 @LocalState var batchMode = false
 @LocalState var batchAnchor: String?
 @LocalState var pendingRemoval: WorkbenchRemoval?
 @LocalState var workspaceBatch: WorkbenchWorkspaceBatch?
 @LocalState var folderEditor: WorkbenchFolderDraft?
 @LocalState var expandedFolders = Set<String>()
 @LocalState var reviewCandidates = [Invoice]()
 @LocalState var review=false
 @LocalState var reviewIDs=Set<String>()
 @LocalState var preview=true
 @LocalState var query=""
 @LocalState var date=""
 @LocalState var checkIDs: Set<String>?
 var checkRows: [Invoice] {
    guard let checkIDs else { return all }
    return s.book.rows.filter { checkIDs.contains($0.id) }
 }
 func openCheck(_ ids: Set<String>?) {
    query = ""; date = ""; checkIDs = ids; page = .mailAgent
 }
 var branch:Set<String>{s.scope(folders)}
 var all:[Invoice]{let ids=branch;return s.book.rows.filter{folders.contains("root") || ids.contains($0.folderId)}}
 var groupLevels: [InvoiceDimension] { InvoiceDimension.decode(groupRaw) }
 var filteredRows: [Invoice] {
    all.filter { row in
        guard filter == "全部" || row.category == filter || (filter == "待复核" && row.status != "已复核") else { return false }
        if !search.isEmpty && ![row.vendor, row.date, row.invoiceNo, row.fileName, row.summary, row.amount.map { String($0) } ?? ""]
            .joined(separator: " ").localizedCaseInsensitiveContains(search) && !row.text.localizedCaseInsensitiveContains(search) { return false }
        return filters.matches(row, checked: s.book.checked)
    }
 }
 var shown: [Invoice] { InvoiceDimension.resolve(filteredRows, levels: groupLevels, path: groupPath) }
 var active:String{folders.count==1 ? folders.first!:"root"}
 var body:some View{
 VStack(spacing: 0) {
 HSplitView{
 VStack(alignment:.leading){
 Label("发票小秘书",systemImage:"doc.text.magnifyingglass").font(.title2.bold()).padding(.horizontal,18).padding(.top,18)
 WorkspaceNavigationList(selection:$page).frame(height:284)
 Divider()
 folderSidebar
 }.frame(minWidth:199,idealWidth:215,maxWidth:320).background(.bar)
 VStack(spacing:0){
 ZStack {
 InvoiceAssistantView(store:s,workRows:target,
     workName:selection.isEmpty && !batchMode ? currentWorkbenchName:"选中的 \(target.count) 张发票",
     askRequest:askRequest, onImport:openFiles,onCheck:openCheck, onRules:{page = .mailbox})
   .opacity(page == .assistant ? 1 : 0).allowsHitTesting(page == .assistant)
   .accessibilityHidden(page != .assistant).disabled(page != .assistant)
 switch page {
 case .assistant: EmptyView()
 case .personal: PersonalizationView(store: s)
 case .ai:AISettingsView()
 case .general:UpdateView()
 case .mailbox:rulesView
 case .mailAgent:matchView
 default:work
 }
 }
 }.frame(maxWidth:.infinity,maxHeight:.infinity)
 }.disabled(s.busy)
 workbenchFooter
 }
 .font(.system(size:bodySize)).tint(invoiceTint(tint))
 .preferredColorScheme(appearance == "跟随系统" ? nil : (appearance == "深色" ? .dark : .light))
 .onChange(of:folders){_,_ in resetWorkbenchSelection();resetWorkbenchFilters();checkIDs=nil}
 .onChange(of:page){old,_ in if old == .mailAgent {checkIDs=nil}}
 .onChange(of:search){_,_ in clearGroupingPath()}.onChange(of:filter){_,_ in clearGroupingPath()}
 .onChange(of:filters){_,_ in clearGroupingPath()}.onChange(of:groupRaw){_,_ in clearGroupingPath()}
 .onReceive(NotificationCenter.default.publisher(for: Notification.Name("ia.openInbox"))) { _ in
    ruleTab = .inbox; page = .mailbox
 }
 .onReceive(NotificationCenter.default.publisher(for: Notification.Name("ia.navigate"))) { notification in
    if let raw = notification.object as? String, let destination = WorkspacePage(rawValue: raw) { page = destination }
 }
 .task { if invoiceLaunchCheck { await verifyPackagedApp() } }
 .sheet(item: $workPanel) { panel in workbenchSheet(panel) }
 .sheet(item:$editor){row in EditView(row:row){updatedRow in
 var v=updatedRow
 v.folderId=s.categoryFolder(v.category,current:v.folderId)
 if duplicate(v,s.book.rows){s.note="票号或文件重复，未保存";return}
 if let i=s.book.rows.firstIndex(where:{$0.id==v.id}){s.book.rows[i]=v;s.book.checked.remove(v.id)}else{s.book.rows.append(v)}
 s.save()
 }}
 .sheet(isPresented:$review){reviewPanel}
 .sheet(item: $workspaceBatch) { batch in SecretaryWorkspaceView(rows: batch.rows) }
 .sheet(item: $folderEditor) { draft in
    WorkbenchFolderSheet(draft: draft, ledger: s.book, accept: saveFolder)
 }
 .alert(pendingRemoval?.title ?? "确认删除", isPresented: Binding(
    get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
 ), presenting: pendingRemoval) { request in
    Button("取消", role: .cancel) {}
    Button("删除", role: .destructive) { confirmRemoval(request) }
 } message: { request in
    Text(request.description + "\n\n" + invoiceText("仅删除工作台记录，磁盘上的原件会保留。"))
 }
 }
 /// Exercise the packaged application with an empty, isolated ledger. Never
 /// accept a directory from the command line and never call a model or updater.
 private func verifyPackagedApp() async {
    var visited = [String]()
    for destination in WorkspacePage.allCases {
        try? await Task.sleep(for: .milliseconds(300))
        NotificationCenter.default.post(name: .init("ia.navigate"), object: destination.rawValue)
        try? await Task.sleep(for: .milliseconds(200))
        guard page == destination, NSApp.windows.contains(where: { $0.isVisible && $0.contentView != nil }) else {
            print("FAIL: \(destination.rawValue)"); exit(1)
        }
        visited.append(destination.rawValue)
    }
    guard !s.blocked, s.book.rows.isEmpty, s.book.folders.count >= standardCategoryFolders.count,
          invoiceText("发票工作台", "en") == "Invoices", invoiceText("发票工作台", "es") == "Facturas" else {
        print("FAIL: resources or isolated ledger"); exit(1)
    }
    print("PASS: \(visited.joined(separator: " / "))")
    NotificationCenter.default.post(name: .init("ia.navigate"), object: WorkspacePage.assistant.rawValue)
    try? await Task.sleep(for: .seconds(1))
    func cpuTime() -> Double {
        var time = timespec()
        guard clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &time) == 0 else { return 0 }
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000
    }
    let before = cpuTime()
    try? await Task.sleep(for: .seconds(2))
    let idleCPU = cpuTime() - before
    guard idleCPU < 1.2 else { print("FAIL: idle interface update loop"); exit(1) }
    print("PASS: idle CPU seconds = \(String(format: "%.3f", idleCPU)) / 2")
    exit(0)
 }
 var reviewPanel:some View{
 VStack(alignment:.leading,spacing:14){
 Text("即将使用 AI 复核以下的 \(reviewIDs.count) 张发票，确定吗？").font(.title2.bold())
 Text(invoiceText("复核需要将勾选票据的识别文字发送至所选 AI 服务。") + " " + invoiceText(SecretaryPreferences().includeRules ? "同时附带报销规则。" : "不附带报销规则。")).foregroundStyle(.secondary)
 HStack {
    Button("全选") { reviewIDs = Set(reviewCandidates.map(\.id)) }
    Button("清空") { reviewIDs = [] }
    Spacer()
    Text("¥ " + money(reviewCandidates.filter { reviewIDs.contains($0.id) })).monospacedDigit()
 }
 List(reviewCandidates){r in Toggle(isOn:Binding(get:{reviewIDs.contains(r.id)},set:{if $0{reviewIDs.insert(r.id)}else{reviewIDs.remove(r.id)}})){
    HStack {
        Text(r.date)
        Text(r.vendor.isEmpty ? r.fileName:r.vendor).lineLimit(1)
        Spacer()
        Text(r.amount == nil ? invoiceText("待补金额") : "¥ " + money([r])).monospacedDigit()
    }
 }}
 HStack{Button("取消"){review=false};Spacer();Button("开始复核"){let batch=reviewCandidates.filter{reviewIDs.contains($0.id)};review=false;s.startBatch(batch, mode: .review)}.disabled(reviewIDs.isEmpty || s.scanRunning).buttonStyle(.borderedProminent)}
 }.padding(22).frame(width:620,height:470)
 }
 func openFiles(){ importFiles(into: active) }
 func importFiles(into dest:String){
 let p=NSOpenPanel();p.allowsMultipleSelection=true;p.allowedContentTypes=InvoiceInbox.extensions.sorted().compactMap{UTType(filenameExtension:$0)}
 if p.runModal() == .OK{ Task{await s.ingest(p.urls,folder:dest)} }
 }
 func csv(_ rows:[Invoice]){
 let p=NSSavePanel();p.nameFieldStringValue="报销明细.csv";guard p.runModal() == .OK,let u=p.url else{return}
 func quote(_ str:String)->String{let prefix="=+-@".contains(str.first ?? " ") ? "'":"";return "\""+prefix+str.replacingOccurrences(of:"\"",with:"\"\"")+"\""}
 var lines=["日期,销售方,票号,类别,金额,摘要,原件"]
 for r in rows{lines.append([r.date,r.vendor,r.invoiceNo,r.category,r.amount==nil ? "":money([r]),r.summary,r.fileName].map(quote).joined(separator:","))}
 do{try ("\u{feff}"+lines.joined(separator:"\r\n")).write(to:u,atomically:true,encoding:.utf8)}catch{s.note=error.localizedDescription}
 }
 var rulesView:some View{
 VStack(alignment:.leading,spacing:16){
 Text("报销规则").font(.largeTitle.bold())
 Picker("规则类型", selection: $ruleTab) {
   ForEach(WorkbenchRulesTab.allCases, id: \.self) { tab in Text(invoiceText(tab.rawValue)).tag(tab) }
 }.labelsHidden().pickerStyle(.segmented)
 switch ruleTab {
 case .archive: WorkbenchRuleEditor(store: s)
 case .inbox: WorkbenchInboxSettings(store: s)
 case .reference:
 WorkspaceCard("AI 复核时参考以下规则"){
 TextEditor(text:Binding(get: { referenceDraft ?? s.book.rules }, set: { referenceDraft = $0 })).font(.body).frame(minHeight:160)
 HStack{Button("导入规则…"){
 let p=NSOpenPanel();p.allowedContentTypes=[.plainText,.pdf,UTType(filenameExtension:"pptx")!]
 if p.runModal() == .OK,let u=p.url{do{referenceDraft=try readRules(u)}catch{s.note=error.localizedDescription}}
 };Spacer();Button("保存规则"){
    guard let referenceDraft else { return }
    var next = s.book
    next.rules = referenceDraft
    do {
        try s.commitLedger(next)
        self.referenceDraft = nil
        s.note = invoiceText("规则已保存")
        InvoiceLog.record("rules.saved")
    } catch { s.note = error.localizedDescription }
 }.buttonStyle(.borderedProminent).disabled(referenceDraft == nil || s.blocked)}
 }
 Text("规则仅用于辅助分类，费用用途和报销资格需要人工确认。").foregroundStyle(.secondary);Spacer()
 }
 }.padding(24)
 }
 var matchView:some View{
 VStack(alignment:.leading,spacing:14){
 Text("逐笔核对").font(.largeTitle.bold())
 HStack{
 Text(invoiceText(checkIDs == nil ? "当前文件夹" : "小秘书选票") + " · " + invoiceText("已核对") + " \(checkRows.filter{s.book.checked.contains($0.id)}.count) / \(checkRows.count)").foregroundStyle(.secondary)
 if checkIDs != nil { Button("切换到当前文件夹") { openCheck(nil) } }
 }
 HStack{TextField("金额，如 49.63",text:$query);TextField("日期，如 12-19（可选）",text:$date);Button("清空条件"){query="";date=""}}.textFieldStyle(.roundedBorder)
 Text("可用 macOS 听写输入金额。请按票号确认同金额的发票。").foregroundStyle(.secondary)
 let matches=checkRows.filter{r in (query.isEmpty || (Double(query) != nil && r.amount.map{String(format:"%.2f",$0)}==Double(query).map{String(format:"%.2f",$0)})) && (date.isEmpty || r.date.contains(date))}
 List(matches){r in
 HStack{VStack(alignment:.leading){Text(r.date + "  ·  " + (r.amount == nil ? invoiceText("待补金额") : "¥ " + money([r])) + "  ·  " + r.vendor).font(.headline);Text(r.invoiceNo.isEmpty ? r.fileName:r.invoiceNo).foregroundStyle(.secondary)}
 Spacer();Button(invoiceText(s.book.checked.contains(r.id) ? "已核对 · 撤销":"确认")){
    var next = s.book
    if !next.checked.insert(r.id).inserted { next.checked.remove(r.id) }
    do { try s.commitLedger(next) } catch { s.note = error.localizedDescription }
 }}
 }.overlay{if matches.isEmpty{Text("没有匹配记录")}}
 }.padding(24)
 }
}
typealias LocalState<T> = SwiftUI.State<T>
