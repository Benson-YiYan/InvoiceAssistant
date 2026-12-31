import AppKit
import CommonCrypto
import Foundation
import PDFKit
import Security
import UniformTypeIdentifiers
import Vision

let dataURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/invoice-sorter")

struct Invoice: Codable, Identifiable {
    var id: String
    var fileName: String
    var filePath: String = ""
    var fileType: String = ""
    var text: String = ""
    var vendor: String = ""
    var date: String = ""
    var invoiceNo: String = ""
    var amount: Double?
    var category: String = "其他"
    var summary: String = ""
    var status: String = "待复核"
    var folderId: String = "root"
    var error: String = ""
}
struct Folder: Codable, Identifiable {
    var id: String
    var name: String
    var parentId: String = "root"
    var category: String?
}
struct AppSettings: Codable {
    var provider = "codex"
    var endpoint = ""
    var model = ""
    var codexCommand = ""
    var harnessCommand = ""
    var codexModel: String?
    var codexEffort: String?
    var harnessModel: String?
    var harnessEffort: String?
}
struct UpdateManifest: Decodable {
    var version: String
    var architecture: String
    var downloadUrl: String
    var sha256: String
    var size: Int
}
let settingsURL = dataURL.appendingPathComponent("settings.json")
let keychainService = "com.benson.invoiceassistant"

func keychainRead() -> String {
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService, kSecAttrAccount as String: "api-key", kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
    return String(data: data, encoding: .utf8) ?? ""
}
func keychainWrite(_ secret: String) {
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService, kSecAttrAccount as String: "api-key"]
    SecItemDelete(query as CFDictionary)
    guard !secret.isEmpty else { return }
    var item = query
    item[kSecValueData as String] = Data(secret.utf8)
    item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    SecItemAdd(item as CFDictionary, nil)
}

import SwiftUI
import CryptoKit
let categories = ["办公费","业务推广费","业务招待费","差旅费","交通费用","待分类"]
let standardCategoryFolders = [
    ("standard-office", "办公费"),
    ("standard-promotion", "业务推广费"),
    ("standard-entertainment", "业务招待费"),
    ("standard-travel", "差旅费"),
    ("standard-transport", "交通费用")
]
let legacyArchiveFolderID = "legacy-archive"
func standardFolderID(_ category: String) -> String? {
    standardCategoryFolders.first { $0.1 == category }?.0
}
func money(_ rows:[Invoice])->String {
 let cents=rows.reduce(Int64(0)){$0+Int64((($1.amount ?? 0)*100).rounded())}
 return String(format:"%.2f",Double(cents)/100)
}
struct Ledger: Codable {
 var rows=[Invoice]()
 var folders=[Folder]()
 var checked=Set<String>()
 var rules="广州市内餐饮按业务推广费初分，异地餐饮和住宿按差旅费初分。混合票按明细条目多数分类，用途不明时待分类。"
 var hashes=[String:String]()
 var schemaVersion=2
}
func duplicate(_ r:Invoice,_ rows:[Invoice])->Bool {
 rows.contains { $0.id != r.id && ((!r.invoiceNo.isEmpty && $0.invoiceNo == r.invoiceNo) || (!r.filePath.isEmpty && $0.filePath == r.filePath)) }
}
@MainActor final class Store:ObservableObject {
 @Published var book=Ledger()
 @Published var note=""
 @Published var busy=false
 let url=dataURL.appendingPathComponent("workspace-v2.json")
 var blocked=false
 init(){
 do{
 let decoder=JSONDecoder()
 if FileManager.default.fileExists(atPath:url.path){ book=try decoder.decode(Ledger.self,from:Data(contentsOf:url)) }
 else{
 for name in ["records","folders"]{
 let u=dataURL.appendingPathComponent(name+".json")
 guard FileManager.default.fileExists(atPath:u.path) else {continue}
 let d=try Data(contentsOf:u)
 if name=="records"{book.rows=try decoder.decode([Invoice].self,from:d)}
 else{book.folders=try decoder.decode([Folder].self,from:d)}
 }
 // Only legacy top-level folders belong in the migration archive.
 // User-created batches in workspace-v2.json must stay at the root on relaunch.
 normalizeFolders()
 note="已读取旧版记录 \(book.rows.count) 笔，旧数据保持不变。"
 }
 }catch{blocked=true;note="读取失败，已暂停保存。"+error.localizedDescription}
 }
 func normalizeFolders(){
 let standardIDs=Set(standardCategoryFolders.map(\.0))
 let atRoot=book.folders.filter{$0.parentId=="root" && !standardIDs.contains($0.id) && $0.id != legacyArchiveFolderID}
 if !atRoot.isEmpty {
 if !book.folders.contains(where:{$0.id==legacyArchiveFolderID}) {
 book.folders.append(Folder(id:legacyArchiveFolderID,name:"旧版分类（保留）",parentId:"root"))
 }
 for i in book.folders.indices where atRoot.contains(where:{$0.id==book.folders[i].id}) {
 book.folders[i].parentId=legacyArchiveFolderID
 }
 }
 let existing=Set(book.folders.map(\.id))
 let missing=standardCategoryFolders.filter{!existing.contains($0.0)}.map{Folder(id:$0.0,name:$0.1,parentId:"root",category:$0.1)}
 book.folders=missing+book.folders
 }
 func ensureStandardFolder(_ id:String){
 guard !book.folders.contains(where:{$0.id==id}),let name=standardCategoryFolders.first(where:{$0.0==id})?.1 else{return}
 book.folders.append(Folder(id:id,name:name,parentId:"root",category:name))
 }
 func categoryFolder(_ category:String,current:String)->String {
 guard let destination=standardFolderID(category) else{return current}
 if current=="root" || standardFolderID(book.folders.first(where:{$0.id==current})?.category ?? "") != nil {
 ensureStandardFolder(destination)
 return destination
 }
 return current
 }
 func save(){
 guard !blocked else{return}
 do{try FileManager.default.createDirectory(at:dataURL,withIntermediateDirectories:true)
 try JSONEncoder().encode(book).write(to:url,options:.atomic)
 }catch{note="保存失败："+error.localizedDescription}
 }
 func scope(_ ids:Set<String>)->Set<String>{
 var set=ids
 while true {let n=set.count;for f in book.folders where set.contains(f.parentId){set.insert(f.id)};if set.count==n{return set}}
 }
 func ingest(_ urls:[URL],folder:String) async {
 busy=true;defer{busy=false}
 var skipped=0,errors=[String]()
 for (index,u) in urls.enumerated(){
 note="正在识别 \(index+1) / \(urls.count) · "+u.lastPathComponent
 do{
 var (r,h)=try await Task.detached(priority:.userInitiated){ () throws -> (Invoice,String) in
 let hash=Data(SHA256.hash(data:try Data(contentsOf:u,options:.mappedIfSafe))).base64EncodedString()
 var row=try extractInvoice(u);row.folderId=folder
 return(row,hash)
 }.value
 r.folderId=categoryFolder(r.category,current:folder)
 if book.hashes.values.contains(h) || duplicate(r,book.rows){skipped+=1;continue}
 book.rows.append(r);book.hashes[r.id]=h;save()
 }catch{errors.append(u.lastPathComponent+" "+error.localizedDescription)}
 }
 note="新增 \(urls.count-skipped-errors.count) 笔，跳过重复 \(skipped) 笔。"+errors.joined(separator:"；")
 if urls.count > skipped + errors.count { SecretaryNotifications.finished("发票导入完成") }
 }
}
