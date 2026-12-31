import AppKit
import CommonCrypto
import Foundation
import PDFKit
import Security
import UniformTypeIdentifiers
import Vision

let invoiceLaunchCheck = ProcessInfo.processInfo.arguments.contains("--invoice-smoke-test")
let dataURL = invoiceLaunchCheck
    ? FileManager.default.temporaryDirectory.appendingPathComponent("InvoiceCheck-" + UUID().uuidString, isDirectory: true)
    : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/invoice-sorter")

struct Invoice: Codable, Identifiable, Equatable {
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

protocol InvoiceAPIKeyStorage {
    func read(account: String) throws -> String?
    func write(_ value: String, account: String) throws
    func remove(account: String) throws
}

struct InvoiceKeychain: InvoiceAPIKeyStorage {
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService, kSecAttrAccount as String: account]
    }
    func read(account: String) throws -> String? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw aiError("无法读取密钥，请检查钥匙串。")
        }
        return value
    }
    func write(_ value: String, account: String) throws {
        let request = query(account)
        let data = Data(value.utf8)
        // Never delete before writing: a cancelled authorization or failed
        // update must leave the previous value intact.
        var status = SecItemUpdate(request as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = request
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw aiError("无法保存密钥，请检查钥匙串。") }
    }
    func remove(account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw aiError("无法清除密钥，请检查钥匙串。") }
    }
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
 // Optional to keep previously saved v2 ledgers readable.
 var archiveRules: [InvoiceArchiveRule]?
 var inbox: InvoiceInbox?
 var inboxes: [InvoiceInbox]?
 var removedHashes: Set<String>?
}
func duplicate(_ r:Invoice,_ rows:[Invoice])->Bool {
 rows.contains { $0.id != r.id && ((!r.invoiceNo.isEmpty && $0.invoiceNo == r.invoiceNo) || (!r.filePath.isEmpty && $0.filePath == r.filePath)) }
}
@MainActor final class Store:ObservableObject {
 @Published var book=Ledger()
 @Published var note=""
 @Published var busy=false
 @Published var scanRunning = false
 @Published var scanStatus = ""
 @Published var workbenchIssues: [WorkbenchIssue] = []
 @Published var batchProgress: WorkbenchProgress?
 var watchTask: Task<Void, Never>?
 var batchTask: Task<Void, Never>?
 let url: URL
 var blocked=false
 init(directory: URL = dataURL, startMonitoring: Bool = true){
 url=directory.appendingPathComponent("workspace-v2.json")
 do{
 let decoder=JSONDecoder()
 if FileManager.default.fileExists(atPath:url.path){ book=try decoder.decode(Ledger.self,from:Data(contentsOf:url)) }
 else{
 for name in ["records","folders"]{
 let u=directory.appendingPathComponent(name+".json")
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
 if startMonitoring && !blocked { scheduleInboxChecks() }
 }
 deinit { watchTask?.cancel(); batchTask?.cancel() }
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
 func persist(_ ledger: Ledger) throws {
 guard !blocked else{ throw SecretaryFileError("账本未成功载入，请先检查本机数据。") }
 try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
 try JSONEncoder().encode(ledger).write(to:url,options:.atomic)
 }
 func save(){
 do{try persist(book)}catch{note="保存失败："+error.localizedDescription}
 }
 func commitLedger(_ next: Ledger) throws {
 try persist(next)
 book = next
 }
 func scope(_ ids:Set<String>)->Set<String>{
 var set=ids
 while true {let n=set.count;for f in book.folders where set.contains(f.parentId){set.insert(f.id)};if set.count==n{return set}}
 }
}
