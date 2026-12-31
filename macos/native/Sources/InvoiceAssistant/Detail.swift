import SwiftUI
import PDFKit
import CryptoKit
struct EditView:View{
 @Environment(\.dismiss) var dismiss
 @LocalState var row:Invoice
 var accept:(Invoice)->Void
 @LocalState var amount=""
 var valid:Bool{amount.range(of:#"^-?\d{1,10}(\.\d{1,2})?$"#,options:.regularExpression) != nil}
 var body:some View{
 VStack(alignment:.leading,spacing:16){
 Text(row.filePath.isEmpty ? "手工登记":"复核发票").font(.title.bold())
 if !row.error.isEmpty{Text(row.error).foregroundStyle(.orange)}
 Form{
 TextField("销售方",text:$row.vendor)
 TextField("开票日期",text:$row.date,prompt:Text("YYYY-MM-DD"))
 TextField("金额（元）",text:$amount)
 TextField("发票号码",text:$row.invoiceNo)
 Picker("费用类别",selection:$row.category){ForEach(categories+(categories.contains(row.category) ? []:[row.category]),id:\.self){Text($0)}}
 TextField("摘要",text:$row.summary,axis:.vertical)
 }.textFieldStyle(.roundedBorder)
 if !row.text.isEmpty{DisclosureGroup("查看识别文字"){ScrollView{Text(row.text).textSelection(.enabled)}.frame(height:150)}}
 HStack{Button("取消"){dismiss()};Spacer();Button("保存"){row.amount=Double(amount);row.status="已复核";row.error="";row.invoiceNo=row.invoiceNo.trimmingCharacters(in:.whitespaces);accept(row);dismiss()}.disabled(!valid).keyboardShortcut(.defaultAction)}
 }.padding(24).frame(width:510).onAppear{amount=row.amount.map{String(format:"%.2f",$0)} ?? ""}
 }
}
func readRules(_ url:URL)throws->String{
 if url.pathExtension.lowercased()=="pdf"{guard let t=PDFDocument(url:url)?.string,!t.isEmpty else{throw CocoaError(.fileReadCorruptFile)};return t}
 if url.pathExtension.lowercased() != "pptx"{return try String(contentsOf:url,encoding:.utf8)}
 let proc=Process(),pipe=Pipe()
 proc.executableURL=URL(fileURLWithPath:"/usr/bin/unzip");proc.arguments=["-p",url.path,"ppt/slides/slide[0-9]*.xml"];proc.standardOutput=pipe
 try proc.run();let d=pipe.fileHandleForReading.readDataToEndOfFile();proc.waitUntilExit()
 guard proc.terminationStatus==0 else{throw CocoaError(.fileReadCorruptFile)}
 let text=String(decoding:d,as:UTF8.self)
 let parts=text.matches(of: #/<a:t[^>]*>([^<]*)<\/a:t>/#).map{String($0.1)}.joined(separator:" ")
 guard !parts.isEmpty else{throw CocoaError(.fileReadCorruptFile)};return parts
}
struct UpdateView:View{
 private let currentVersion = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "开发版"
 @LocalState var status="从 GitHub 正式发布版本中查找 Apple 芯片安装包。"
 @LocalState var busy=false
 @LocalState var asset:Asset?
 struct Asset:Decodable{var name:String;var browser_download_url:URL;var digest:String?}
 struct Release:Decodable{var assets:[Asset];var prerelease:Bool;var draft:Bool}
 var body:some View{
 VStack(alignment:.leading,spacing:20){
 Text("检查更新").font(.largeTitle.bold())
 WorkspaceCard("发票小秘书 · Mac \(currentVersion)"){
 Text(status).textSelection(.enabled)
 HStack{
 Button("检查更新"){Task{await check()}}.buttonStyle(.borderedProminent)
 if let a=asset{Button("下载安装包并打开"){Task{await download(a)}}}
 if busy{ProgressView().controlSize(.small)}
 }.disabled(busy)
 }
 Spacer()
 }.padding(24)
 }
 func check()async{
 busy=true;defer{busy=false};asset=nil
 do{let (data,res)=try await URLSession.shared.data(from:URL(string:"https://api.github.com/repos/Benson-YiYan/InvoiceAssistant/releases?per_page=100")!)
 guard (res as? HTTPURLResponse)?.statusCode==200 else{throw URLError(.badServerResponse)}
 let releases=try JSONDecoder().decode([Release].self,from:data)
 for a in releases.filter({!$0.draft && !$0.prerelease}).flatMap({$0.assets}){
 guard a.name.range(of:#"^InvoiceAssistant-[0-9]+\.[0-9]+\.[0-9]+-arm64\.pkg$"#,options:.regularExpression) != nil,a.browser_download_url.absoluteString.hasPrefix("https://github.com/Benson-YiYan/InvoiceAssistant/releases/download/") else{continue}
 if String(a.name.split(separator:"-")[1]).compare(currentVersion,options:.numeric) == .orderedDescending{asset=a;status="发现新版本 "+a.name;return}
 }
 status="未发现更新的 Mac 安装包。"
 }catch{status=error.localizedDescription}
 }
 func download(_ a:Asset)async{
 busy=true;defer{busy=false}
 do{let (url,_)=try await URLSession.shared.download(from:a.browser_download_url)
 let sum=SHA256.hash(data:try Data(contentsOf:url)).map{String(format:"%02x",$0)}.joined()
 guard a.digest=="sha256:"+sum else{status="未通过 SHA-256 校验，已停止安装。";return}
 let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
 try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
 let dest=dir.appendingPathComponent(a.name);try FileManager.default.moveItem(at:url,to:dest);NSWorkspace.shared.open(dest)
 }catch{status=error.localizedDescription}
 }
}
