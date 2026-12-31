import SwiftUI
import PDFKit
import QuickLookUI
import UniformTypeIdentifiers

@main struct InvoiceApp: App {
 var body:some Scene { Window("发票小秘书",id:"main"){ Desktop().frame(minWidth:980,minHeight:620) }.defaultSize(width:1260,height:800) }
}
struct Preview:NSViewRepresentable {
 let path:String
 func makeNSView(context:Context)->QLPreviewView{QLPreviewView(frame:.zero,style:.normal)!}
 func updateNSView(_ v:QLPreviewView,context:Context){v.previewItem=URL(fileURLWithPath:path) as NSURL}
}
struct Desktop:View {
 @StateObject var s=Store()
 @LocalState var page:WorkspacePage? = .assistant
 @LocalState var folders:Set<String>=["root"]
 @LocalState var selection=Set<String>()
 @LocalState var filter="全部"
 @LocalState var search=""
 @LocalState var editor:Invoice?
 @LocalState var newFolder=false
 @LocalState var name=""
 @LocalState var confirm=""
 @LocalState var review=false
 @LocalState var reviewIDs=Set<String>()
 @LocalState var preview=true
 @LocalState var query=""
 @LocalState var date=""
 @LocalState var result=""
 var branch:Set<String>{s.scope(folders)}
 var all:[Invoice]{let ids=branch;return s.book.rows.filter{folders.contains("root") || ids.contains($0.folderId)}}
 var shown:[Invoice]{all.filter{r in (filter=="全部" || r.category==filter || (filter=="待复核" && r.status != "已复核")) && (search.isEmpty || [r.vendor,r.date,r.invoiceNo,r.fileName,r.summary,r.amount.map{String($0)} ?? ""].joined().localizedCaseInsensitiveContains(search))}}
 var target:[Invoice]{selection.isEmpty ? shown:shown.filter{selection.contains($0.id)}}
 var active:String{folders.count==1 ? folders.first!:"root"}
 var body:some View{
 HSplitView{
 VStack(alignment:.leading){
 Label("发票小秘书",systemImage:"doc.text.magnifyingglass").font(.title2.bold()).padding(.horizontal,18).padding(.top,18)
 WorkspaceNavigationList(selection:$page).frame(height:248)
 Divider()
 HStack{Text("报销批次与文件夹").font(.headline);Spacer();Button{newFolder=true}label:{Image(systemName:"folder.badge.plus")}.disabled(folders.count != 1)}.padding(.horizontal,12)
 List(selection:$folders){
 Label("全部发票",systemImage:"tray.full").tag("root")
 folderTree("root",[])
 }.listStyle(.sidebar)
 Button("删除所选文件夹"){confirm="文件夹及其中的全部记录"}.disabled(folders.isEmpty || folders.contains("root")).padding(12)
 }.frame(minWidth:199,idealWidth:215,maxWidth:320).background(.bar)
 VStack(spacing:0){
 switch page{
 case .assistant:InvoiceAssistantView(store:s,rows:selection.isEmpty ? all:target,scopeName:selection.isEmpty ? (s.book.folders.first{$0.id==active}?.name ?? "全部发票"):"选中的 \(target.count) 张发票",onImport:openFiles,onCheck:{page = .mailAgent})
 case .ai:AISettingsView()
 case .general:UpdateView()
 case .mailbox:rulesView
 case .mailAgent:matchView
 default:work
 }
 if !s.note.isEmpty{Divider();HStack{if s.busy{ProgressView().controlSize(.small)};Text(s.note).lineLimit(3).textSelection(.enabled);Spacer();Button("关闭"){s.note=""}.buttonStyle(.plain)}.padding(10)}
 }.frame(maxWidth:.infinity,maxHeight:.infinity)
 }.disabled(s.busy)
 .onChange(of:folders){_,_ in selection=[];search="";filter="全部"}
 .onChange(of:search){selection=[]}.onChange(of:filter){selection=[]}
 .sheet(item:$editor){row in EditView(row:row){updatedRow in
 var v=updatedRow
 v.folderId=s.categoryFolder(v.category,current:v.folderId)
 if duplicate(v,s.book.rows){s.note="票号或文件重复，未保存";return}
 if let i=s.book.rows.firstIndex(where:{$0.id==v.id}){s.book.rows[i]=v;s.book.checked.remove(v.id)}else{s.book.rows.append(v)}
 s.save()
 }}
 .sheet(isPresented:$review){reviewPanel}
 .alert("新建批次或子文件夹",isPresented:$newFolder){TextField("名称",text:$name);Button("取消",role:.cancel){};Button("创建"){let id=UUID().uuidString;s.book.folders.append(Folder(id:id,name:name,parentId:active));name="";folders=[id];s.save()}.disabled(name.trimmingCharacters(in:.whitespaces).isEmpty)}
 .alert("删除"+confirm+"？",isPresented:Binding(get:{!confirm.isEmpty},set:{if !$0{confirm=""}})){
 Button("取消",role:.cancel){}
 Button("删除",role:.destructive){
 let ids=confirm.hasPrefix("文件夹") ? branch:[]
 let removed=Set(s.book.rows.filter{ids.contains($0.folderId) || (ids.isEmpty && selection.contains($0.id))}.map(\.id))
 s.book.rows.removeAll{removed.contains($0.id)};s.book.checked.subtract(removed)
 for id in removed{s.book.hashes[id]=nil}
 s.book.folders.removeAll{ids.contains($0.id)};selection=[];if !ids.isEmpty{folders=["root"]};s.save()
 }
 }message:{Text("只删除新版中的记录，保留磁盘上的原件。")}
 }
 func folderTree(_ parent:String,_ seen:Set<String>)->AnyView{
 let children=s.book.folders.filter{$0.parentId==parent && !seen.contains($0.id)}
 return AnyView(ForEach(children){f in
 if s.book.folders.contains(where:{$0.parentId==f.id}){DisclosureGroup{folderTree(f.id,seen.union([f.id]))}label:{Label(f.name,systemImage:"folder")}.tag(f.id)}
 else{Label(f.name,systemImage:"folder").tag(f.id)}
 })
 }
 var work:some View{
 VStack(alignment:.leading,spacing:14){
 HStack{
 VStack(alignment:.leading,spacing:5){
 Text(folders.count>1 ? "已选 \(folders.count) 个文件夹":s.book.folders.first{$0.id==active}?.name ?? "全部发票").font(.title.bold())
 Text("\(selection.isEmpty ? "当前范围":"已选择") · \(target.count) 笔     待补金额 \(target.filter{$0.amount==nil}.count) 笔").foregroundStyle(.secondary)
 }
 Spacer();Text("¥ "+money(target)).font(.system(size:30,weight:.semibold,design:.rounded)).monospacedDigit()
 }.padding(.bottom,6)
 HStack{
 Button("导入发票",systemImage:"square.and.arrow.down"){openFiles()}.buttonStyle(.borderedProminent).disabled(folders.count != 1)
 Button("手工登记"){editor=Invoice(id:UUID().uuidString,fileName:"纸质票据",category:"待分类",folderId:active)}.disabled(folders.count != 1)
 Button("AI 复核",systemImage:"sparkles"){reviewIDs=Set(reviewRows.map(\.id));review=true}.disabled(reviewRows.isEmpty)
 Button("问小秘书",systemImage:"bubble.left.and.text.bubble.right"){page = .assistant}
 Menu("导出"){
 Button("支付证明单 PDF"){output(true)}
 Button("发票粘贴排版 PDF"){output(false)}
 Button("明细 CSV"){csv()}
 }.disabled(target.isEmpty).fixedSize()
 Spacer()
 Button{preview.toggle()}label:{Image(systemName:"sidebar.right")}.help("切换原件预览")
 }
 HStack{
 TextField("搜索商户、票号、日期或金额",text:$search).textFieldStyle(.roundedBorder)
 Picker("",selection:$filter){ForEach(["全部","待复核"]+Array(Set(categories+s.book.rows.map(\.category))).sorted(),id:\.self){Text($0)}}.frame(width:145)
 Button("编辑"){editor=target.first}.disabled(selection.count != 1)
 Menu("移到"){Button("根目录"){move("root")};ForEach(s.book.folders){f in Button(f.name){move(f.id)}}}.fixedSize().disabled(selection.isEmpty)
 Button(role:.destructive){confirm="选中的 \(selection.count) 笔记录"}label:{Image(systemName:"trash")}.disabled(selection.isEmpty)
 }
 HSplitView{
 List(shown,selection:$selection){r in
 HStack{
 Image(systemName:r.filePath.isEmpty ? "doc.badge.plus":"doc.text").font(.title2).foregroundStyle(Color.accentColor)
 VStack(alignment:.leading,spacing:5){
 Text(r.vendor.isEmpty ? r.fileName:r.vendor).font(.headline).lineLimit(1)
 Text([r.date,r.category,r.filePath.isEmpty ? "缺电子原件":r.status].filter{!$0.isEmpty}.joined(separator:" · ")).font(.callout).foregroundStyle(.secondary).lineLimit(1)
 }
 Spacer()
 if s.book.checked.contains(r.id){Image(systemName:"checkmark.circle.fill").foregroundStyle(.green)}
 Text(r.amount.map{String(format:"¥ %.2f",$0)} ?? "待补金额").monospacedDigit().fontWeight(.medium)
 }.padding(.vertical,6).contentShape(Rectangle()).contextMenu{Button("编辑"){editor=r};if !r.filePath.isEmpty{Button("在访达中显示"){NSWorkspace.shared.selectFile(r.filePath,inFileViewerRootedAtPath:"")}}}.tag(r.id)
 }.listStyle(.inset).frame(minWidth:340).overlay{if shown.isEmpty{ContentUnavailableView("暂无匹配的发票",systemImage:"tray",description:Text("导入 PDF、图片或 Word 文件，或调整筛选条件。"))}}
 if preview{
 Group{if selection.count==1,let r=target.first{
 if !r.filePath.isEmpty && FileManager.default.fileExists(atPath:r.filePath){Preview(path:r.filePath).id(r.id)}
 else{ContentUnavailableView("暂无原件",systemImage:"doc.badge.ellipsis",description:Text(r.summary))}
 }else{ContentUnavailableView("原件预览",systemImage:"doc.viewfinder",description:Text("选中 1 笔查看原件\n按住 ⌘ 多选可合计金额"))}}.frame(minWidth:260,idealWidth:370,maxWidth:.infinity,maxHeight:.infinity)
 }
 }.background(.background).clipShape(RoundedRectangle(cornerRadius:10))
 }.padding(20)
 }
 var reviewRows:[Invoice]{(selection.isEmpty ? all:target).filter{!$0.text.isEmpty}}
 var reviewPanel:some View{
 VStack(alignment:.leading,spacing:14){
 Text("即将使用 AI 复核以下的 \(reviewIDs.count) 张发票，确定吗？").font(.title2.bold())
 Text("勾选票据的文字信息将发送至所选 AI 服务。").foregroundStyle(.secondary)
 List(reviewRows){r in Toggle(isOn:Binding(get:{reviewIDs.contains(r.id)},set:{if $0{reviewIDs.insert(r.id)}else{reviewIDs.remove(r.id)}})){Text("\(r.date)    \(r.vendor.isEmpty ? r.fileName:r.vendor)    ¥ \(money([r]))")}}
 HStack{Button("取消"){review=false};Spacer();Button("开始复核"){let batch=reviewRows.filter{reviewIDs.contains($0.id)};review=false;Task{await runAI(batch)}}.disabled(reviewIDs.isEmpty).buttonStyle(.borderedProminent)}
 }.padding(22).frame(width:620,height:470)
 }
 func runAI(_ batch:[Invoice]) async{
 s.busy=true;defer{s.busy=false}
 var done=0
 for row in batch{
 do{var v=try await aiReview(row,rules:s.book.rules)
 guard let i=s.book.rows.firstIndex(where:{$0.id==row.id}),!duplicate(v,s.book.rows) else{continue}
 v.amount=row.amount ?? v.amount;v.invoiceNo=row.invoiceNo.isEmpty ? v.invoiceNo:row.invoiceNo
 v.folderId=s.categoryFolder(v.category,current:v.folderId)
 v.status="AI 已整理，待复核";s.book.rows[i]=v;s.save();done+=1
 }catch{s.note="已整理 \(done) 笔。"+error.localizedDescription;return}
 }
 s.note="已整理 \(done) 笔，跳过 \(batch.count-done) 笔。"
 }
 func openFiles(){
 let p=NSOpenPanel();p.allowsMultipleSelection=true;p.allowedContentTypes=["pdf","png","jpg","jpeg","doc","docx"].compactMap{UTType(filenameExtension:$0)}
 if p.runModal() == .OK{let dest=active;Task{await s.ingest(p.urls,folder:dest)}}
 }
 func move(_ id:String){for i in s.book.rows.indices where selection.contains(s.book.rows[i].id){s.book.rows[i].folderId=id};selection=[];s.save()}
 func output(_ proof:Bool){do{let url=try exportPDF(target,proof:proof);NSWorkspace.shared.open(url)}catch{s.note=error.localizedDescription}}
 func csv(){
 let p=NSSavePanel();p.nameFieldStringValue="报销明细.csv";guard p.runModal() == .OK,let u=p.url else{return}
 func quote(_ str:String)->String{let prefix="=+-@".contains(str.first ?? " ") ? "'":"";return "\""+prefix+str.replacingOccurrences(of:"\"",with:"\"\"")+"\""}
 var lines=["日期,销售方,票号,类别,金额,摘要,原件"]
 for r in target{lines.append([r.date,r.vendor,r.invoiceNo,r.category,r.amount==nil ? "":money([r]),r.summary,r.fileName].map(quote).joined(separator:","))}
 do{try ("\u{feff}"+lines.joined(separator:"\r\n")).write(to:u,atomically:true,encoding:.utf8)}catch{s.note=error.localizedDescription}
 }
 var rulesView:some View{
 VStack(alignment:.leading,spacing:16){
 Text("报销规则").font(.largeTitle.bold())
 WorkspaceCard("AI 复核时参考以下规则"){
 TextEditor(text:$s.book.rules).font(.body).frame(minHeight:160)
 HStack{Button("导入规则…"){
 let p=NSOpenPanel();p.allowedContentTypes=[.plainText,.pdf,UTType(filenameExtension:"pptx")!]
 if p.runModal() == .OK,let u=p.url{do{s.book.rules=try readRules(u)}catch{s.note=error.localizedDescription}}
 };Spacer();Button("保存规则"){s.save();s.note="规则已保存"}.buttonStyle(.borderedProminent)}
 }
 Text("规则仅用于辅助分类，费用用途和报销资格需要人工确认。").foregroundStyle(.secondary);Spacer()
 }.padding(24)
 }
 var matchView:some View{
 VStack(alignment:.leading,spacing:14){
 Text("逐笔核对").font(.largeTitle.bold())
 Text("当前文件夹 · 已核对 \(all.filter{s.book.checked.contains($0.id)}.count) / \(all.count) 笔").foregroundStyle(.secondary)
 HStack{TextField("金额，如 49.63",text:$query);TextField("日期，如 12-19（可选）",text:$date);Button("清空条件"){query="";date=""}}.textFieldStyle(.roundedBorder)
 Text("可用 macOS 听写输入金额。请按票号确认同金额的发票。").foregroundStyle(.secondary)
 let matches=all.filter{r in (query.isEmpty || (Double(query) != nil && r.amount.map{String(format:"%.2f",$0)}==Double(query).map{String(format:"%.2f",$0)})) && (date.isEmpty || r.date.contains(date))}
 List(matches){r in
 HStack{VStack(alignment:.leading){Text("\(r.date)  ·  ¥ \(money([r]))  ·  \(r.vendor)").font(.headline);Text(r.invoiceNo.isEmpty ? r.fileName:r.invoiceNo).foregroundStyle(.secondary)}
 Spacer();Button(s.book.checked.contains(r.id) ? "已核对 · 撤销":"确认"){if !s.book.checked.insert(r.id).inserted{s.book.checked.remove(r.id)};s.save()}}
 }.overlay{if matches.isEmpty{Text("没有匹配记录")}}
 }.padding(24)
 }
}
typealias LocalState<T> = SwiftUI.State<T>
