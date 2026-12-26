import SwiftUI
import UniformTypeIdentifiers
import UIKit
import PhotosUI
import PDFKit
import AVFoundation
import CoreText
import CoreFoundation
import ZIPFoundation
import SwiftSoup

// MARK: - User-managed online book sources, with local chapter caching
// This is intentionally a documented subset of common Legado JSON rules.
// No arbitrary JavaScript, credentials, login bypass, or remote code is executed.
struct SourceSpec: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var base: String
    var group: String
    var enabled = true
    var searchURL: String
    var resultList: String
    var titleRule: String
    var authorRule: String
    var detailLink: String
    var coverRule: String
    var descriptionRule: String
    var tocLink: String
    var chapterList: String
    var chapterTitle: String
    var chapterLink: String
    var contentRule: String
    var nextPageRule: String
    var unsupported: String? = nil
}
struct SourceHit: Identifiable, Hashable {
    var id: String { source.id.uuidString + "|" + url.absoluteString }
    let source: SourceSpec
    let title: String
    let author: String
    let url: URL
    let cover: URL?
    let summary: String
}
struct RemoteChapter: Identifiable, Hashable {
    var id: String { url.absoluteString }
    let title: String
    let url: URL
    let order: Int
}

// Network is opt-in and ephemeral. No app account, uploads, cookies, or persistent web cache.
final class SameHostRedirects: NSObject, URLSessionTaskDelegate {
    let hosts: Set<String>
    init(hosts: Set<String>) { self.hosts = hosts }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, SourceNetwork.permitted(url, hosts: hosts) else { completionHandler(nil); return }
        completionHandler(request)
    }
}
enum SourceNetwork {
    static func permitted(_ url: URL, hosts: Set<String>) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), hosts.contains(host), url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        // Reject local/special-use literal names and IP literals. Intended for public HTTPS book sources.
        guard host.contains("."), !host.hasSuffix(".local"), !host.hasSuffix(".internal"), !host.hasSuffix(".localhost"), !host.contains(":"), host.range(of: #"^\d+(\.\d+){0,3}$"#, options: .regularExpression) == nil else { return false }
        return true
    }
    static func base(_ value: String) throws -> URL {
        guard let url = URL(string:value.trimmingCharacters(in:.whitespacesAndNewlines)), let host=url.host?.lowercased(), permitted(url,hosts:[host]) else { throw ReaderError.message("仅支持不含登录信息的公开 HTTPS 网址。") }
        return url
    }
    static func resolve(_ value: String, relativeTo base: URL, source: URL) throws -> URL {
        guard !value.isEmpty, let url=URL(string:value,relativeTo:base)?.absoluteURL, let host=source.host?.lowercased(), permitted(url,hosts:[host]) else {throw ReaderError.message("链接为空、不是 HTTPS，或跳出了当前书源域名。")}
        var components=URLComponents(url:url,resolvingAgainstBaseURL:false)
        components?.fragment=nil
        return components?.url ?? url
    }
    static func get(_ url: URL, limit: Int = 4_000_000, hosts: Set<String>? = nil) async throws -> Data {
        let allowed=hosts ?? Set([url.host?.lowercased() ?? ""])
        guard permitted(url,hosts:allowed) else {throw ReaderError.message("拒绝访问无效或非 HTTPS 地址")}
        let config=URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies=false; config.httpCookieStorage=nil; config.urlCredentialStorage=nil
        config.timeoutIntervalForRequest=20; config.timeoutIntervalForResource=50
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegate=SameHostRedirects(hosts:allowed)
        let session=URLSession(configuration:config,delegate:delegate,delegateQueue:nil)
        defer {session.finishTasksAndInvalidate()}
        var request=URLRequest(url:url)
        request.setValue("NaifuReader/2.1",forHTTPHeaderField:"User-Agent")
        let (stream,response)=try await session.bytes(for:request)
        guard let status=response as? HTTPURLResponse,(200...299).contains(status.statusCode),let final=response.url,permitted(final,hosts:allowed) else{throw ReaderError.message("书源访问失败或发生不受支持的跳转")}
        if response.expectedContentLength>Int64(limit){throw ReaderError.message("响应超过大小限制")}
        var data=Data()
        for try await byte in stream {
            if data.count>=limit{throw ReaderError.message("响应超过大小限制")}
            data.append(byte)
        }
        try Task.checkCancellation()
        return data
    }
}
enum SourceJSON {
    static func string(_ object:[String:Any],_ key:String)->String { (object[key] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines) }
    static func read(_ data:Data)throws->([SourceSpec],Int) {
        guard data.count<=2_000_000 else{throw ReaderError.message("书源文件超过 2MB")}
        let json=try JSONSerialization.jsonObject(with:data)
        // Accept app backups, standard array or a single conventional rule object.
        if let own=try? JSONDecoder().decode([SourceSpec].self,from:data) {return (Array(own.prefix(300)).map(validate),max(0,own.count-300))}
        let rules:[[String:Any]]
        if let array=json as? [[String:Any]] {rules=array}
        else if let single=json as? [String:Any] {rules=[single]}
        else {throw ReaderError.message("书源应为 JSON 对象或数组")}
        var parsed:[SourceSpec]=[]
        var skipped=0
        for item in rules.prefix(300) {
            let base=string(item,"bookSourceUrl")
            let name=string(item,"bookSourceName")
            guard !base.isEmpty,!name.isEmpty else {skipped+=1;continue}
            let sr=item["ruleSearch"] as? [String:Any] ?? [:]
            let br=item["ruleBookInfo"] as? [String:Any] ?? [:]
            let tr=item["ruleToc"] as? [String:Any] ?? [:]
            let cr=item["ruleContent"] as? [String:Any] ?? [:]
            var source=SourceSpec(name:name,base:base,group:string(item,"bookSourceGroup"),enabled:item["enabled"] as? Bool ?? true,searchURL:string(item,"searchUrl"),resultList:string(sr,"bookList"),titleRule:string(sr,"name"),authorRule:string(sr,"author"),detailLink:string(sr,"bookUrl"),coverRule:string(sr,"coverUrl"),descriptionRule:string(sr,"intro"),tocLink:string(br,"tocUrl"),chapterList:string(tr,"chapterList"),chapterTitle:string(tr,"chapterName"),chapterLink:string(tr,"chapterUrl"),contentRule:string(cr,"content"),nextPageRule:string(cr,"nextContentUrl"))
            if item["header"] != nil && !string(item,"header").isEmpty || !string(item,"loginUrl").isEmpty || !string(tr,"nextTocUrl").isEmpty || !string(tr,"preUpdateJs").isEmpty || !string(cr,"replaceRegex").isEmpty {
                source.unsupported="需要登录、请求头、目录分页或特殊脚本/净化规则，暂不支持"
            }
            parsed.append(validate(source))
        }
        skipped += max(0,rules.count-300)
        guard !parsed.isEmpty else {throw ReaderError.message("没有识别到有效的书源定义")}
        return (parsed,skipped)
    }
    static func validate(_ source:SourceSpec)->SourceSpec {
        var s=source
        if s.unsupported==nil {
            do {
                _=try SourceNetwork.base(s.base)
                guard s.searchURL.contains("{{key}}") || s.searchURL.contains("{key}") else {throw ReaderError.message("搜索地址缺少 {{key}}")}
                guard !s.searchURL.contains(",{"),!s.searchURL.contains(", {"),!s.searchURL.lowercased().contains("@js"),!s.searchURL.contains("<js") else{throw ReaderError.message("暂不支持 POST 或脚本搜索")}
                for r in [s.resultList,s.titleRule,s.detailLink,s.chapterList,s.chapterTitle,s.chapterLink,s.contentRule] { guard !r.isEmpty else {throw ReaderError.message("缺少必要的搜索、目录或正文规则")}; _=try SourceCSS.rule(r) }
                for r in [s.authorRule,s.coverRule,s.descriptionRule,s.tocLink,s.nextPageRule] where !r.isEmpty { _=try SourceCSS.rule(r) }
            } catch {s.unsupported=error.localizedDescription}
        }
        if s.unsupported != nil {s.enabled=false}
        return s
    }
}
enum SourceCSS {
    struct Rule { let selector: String; let output: String }
    static func rule(_ input:String)throws->Rule {
        var s=input.trimmingCharacters(in:.whitespacesAndNewlines)
        if s.hasPrefix("@css:"){s=String(s.dropFirst(5))}
        let prohibited=["@js:","<js>","</js>","@json:","@xpath:","##","&&","||","{{","@put:","@get:"]
        guard !prohibited.contains(where:{s.lowercased().contains($0)}),!s.hasPrefix("//"),!s.hasPrefix("$.") else {throw ReaderError.message("不支持 JavaScript、XPath、JSONPath 或复杂组合规则")}
        var output=""
        if let at=s.lastIndex(of:"@") {
            let suffix=String(s[s.index(after:at)...])
            let supported=["text","ownText","html","href","src","data-src","title","content","alt"]
            if supported.contains(suffix) {output=suffix;s=String(s[..<at])}
        }
        // Convert the simple class.foo / id.foo / tag.a chain to ordinary CSS.
        if s.contains("@") || s.hasPrefix("class.") || s.hasPrefix("id.") || s.hasPrefix("tag.") {
            let pieces=s.components(separatedBy:"@")
            var selectors:[String]=[]
            for p in pieces {
                let part=p.components(separatedBy:".")
                if part.count>=2,["class","id","tag"].contains(part[0]) {
                    guard part.dropFirst(2).isEmpty else{throw ReaderError.message("暂不支持带索引的旧式书源规则")}
                    selectors.append((part[0]=="class" ? "." : part[0]=="id" ? "#" : "")+part[1])
                } else if !p.isEmpty && !p.contains("@") {selectors.append(p)}
            }
            s=selectors.joined(separator:" ")
        }
        if s.isEmpty && output.isEmpty {throw ReaderError.message("规则为空")}
        guard !s.contains("@"),s.count<=600 else{throw ReaderError.message("不支持此选择器")}
        if !s.isEmpty {
            // Parse and validate the selector without contacting the website.
            do { _=try SwiftSoup.parse("<html><body></body></html>").select(s) }
            catch { throw ReaderError.message("不支持的 CSS 规则：\(s)") }
        }
        return Rule(selector:s,output:output)
    }
    static func elements(_ root:Element,_ raw:String)throws->[Element] {
        let r=try rule(raw);if r.selector.isEmpty{return [root]}
        return try root.select(r.selector).array()
    }
    static func value(_ root:Element,_ raw:String,defaultOutput:String="text")throws->String {
        guard !raw.isEmpty else{return ""}
        let r=try rule(raw)
        guard let e=try elements(root,raw).first else{return ""}
        switch r.output.isEmpty ? defaultOutput:r.output {
        case "text":return try e.text()
        case "ownText":return try e.ownText()
        case "html":return try e.html()
        case let attr:return try e.attr(attr)
        }
    }
    static func body(_ root:Element,_ raw:String)throws->String {
        let list=try elements(root,raw)
        let r=try rule(raw)
        return try list.map { e in
            if r.output=="text"{return BookParser.plainHTML(try e.html())}
            if r.output=="ownText"{return try e.ownText()}
            return BookParser.plainHTML(try e.html())
        }.joined(separator:"\n\n").trimmingCharacters(in:.whitespacesAndNewlines)
    }
}
enum SourceEngine {
    static func search(_ text:String,in source:SourceSpec)async throws->[SourceHit]{
        let base=try SourceNetwork.base(source.base)
        var allowed=CharacterSet.urlQueryAllowed; allowed.remove(charactersIn:"&=+?#%/{}")
        guard let query=text.addingPercentEncoding(withAllowedCharacters:allowed) else{throw ReaderError.message("搜索词无法编码")}
        let raw=source.searchURL.replacingOccurrences(of:"{{key}}",with:query).replacingOccurrences(of:"{key}",with:query).replacingOccurrences(of:"{{page}}",with:"1")
        guard !raw.contains("{{") else{throw ReaderError.message("搜索地址包含暂未支持的变量")}
        let address=try SourceNetwork.resolve(raw,relativeTo:base,source:base)
        let data=try await SourceNetwork.get(address)
        guard let html=BookParser.decode(data) else{throw ReaderError.message("网页编码无法识别")}
        return try parseSearch(html,source:source,page:address)
    }
    static func parseSearch(_ html:String,source:SourceSpec,page:URL)throws->[SourceHit]{
        let base=try SourceNetwork.base(source.base)
        let doc=try SwiftSoup.parse(html)
        var results:[SourceHit]=[]
        for row in try SourceCSS.elements(doc,source.resultList).prefix(100) {
            let name=try SourceCSS.value(row,source.titleRule)
            let link=try SourceCSS.value(row,source.detailLink,defaultOutput:"href")
            guard !name.isEmpty,let url=try? SourceNetwork.resolve(link,relativeTo:page,source:base) else{continue}
            let author=(try? SourceCSS.value(row,source.authorRule)) ?? ""
            let intro=(try? SourceCSS.value(row,source.descriptionRule)) ?? ""
            let cover=(try? SourceCSS.value(row,source.coverRule,defaultOutput:"src")) ?? ""
            results.append(SourceHit(source:source,title:name,author:author,url:url,cover:try? SourceNetwork.resolve(cover,relativeTo:page,source:base),summary:intro))
        }
        var seen=Set<String>()
        return results.filter{seen.insert($0.id).inserted}
    }
    static func catalog(_ hit:SourceHit)async throws->[RemoteChapter]{
        let base=try SourceNetwork.base(hit.source.base)
        let data=try await SourceNetwork.get(hit.url)
        guard let html=BookParser.decode(data) else{throw ReaderError.message("详情页无法解码")}
        var doc=try SwiftSoup.parse(html)
        var page=hit.url
        if !hit.source.tocLink.isEmpty {
            let link=try SourceCSS.value(doc,hit.source.tocLink,defaultOutput:"href")
            if !link.isEmpty {
                let next=try SourceNetwork.resolve(link,relativeTo:page,source:base)
                if next != page {
                    let d=try await SourceNetwork.get(next)
                    guard let s=BookParser.decode(d) else{throw ReaderError.message("目录页无法解码")}
                    doc=try SwiftSoup.parse(s);page=next
                }
            }
        }
        var results:[RemoteChapter]=[];var seen=Set<String>()
        for ele in try SourceCSS.elements(doc,hit.source.chapterList).prefix(5000) {
            let title=try SourceCSS.value(ele,hit.source.chapterTitle)
            let href=try SourceCSS.value(ele,hit.source.chapterLink,defaultOutput:"href")
            guard !title.isEmpty,let url=try? SourceNetwork.resolve(href,relativeTo:page,source:base),seen.insert(url.absoluteString).inserted else{continue}
            results.append(RemoteChapter(title:title,url:url,order:results.count))
        }
        guard !results.isEmpty else{throw ReaderError.message("未识别到目录，可能是网站改版或规则不兼容")}
        return results
    }
    static func chapter(_ remote:RemoteChapter,source:SourceSpec)async throws->Chapter{
        let base=try SourceNetwork.base(source.base)
        var address=remote.url;var seen=Set<String>();var text:[String]=[]
        // Follow only distinct, same-origin explicitly configured chapter continuation links.
        for _ in 0..<6 {
            guard seen.insert(address.absoluteString).inserted else{break}
            let data=try await SourceNetwork.get(address)
            guard let html=BookParser.decode(data) else{throw ReaderError.message("正文编码无法识别")}
            let doc=try SwiftSoup.parse(html)
            let body=try SourceCSS.body(doc,source.contentRule)
            guard !body.isEmpty else{throw ReaderError.message("正文为空：\(remote.title)")}
            text.append(body)
            if source.nextPageRule.isEmpty{break}
            let next=try SourceCSS.value(doc,source.nextPageRule,defaultOutput:"href")
            if next.isEmpty{break}
            guard let u=try? SourceNetwork.resolve(next,relativeTo:address,source:base),u != address else{break}
            address=u
        }
        return Chapter(title:remote.title,text:text.joined(separator:"\n\n"),remoteURL:remote.url.absoluteString,remoteOrder:remote.order)
    }
    // A self-contained rule test: no website contacts and no external copyrighted content.
    static func demoTest()throws->String{
        let data=Data("""
        {"bookSourceName":"本地规则测试","bookSourceUrl":"https://example.org/","searchUrl":"/search?q={{key}}","ruleSearch":{"bookList":".book","name":"h2@text","bookUrl":"a@href","author":".author@text"},"ruleToc":{"chapterList":"a.chapter","chapterName":"@text","chapterUrl":"@href"},"ruleContent":{"content":"article"}}
        """.utf8)
        guard let source=try SourceJSON.read(data).0.first,source.unsupported==nil else{throw ReaderError.message("规则自测失败")}
        let hits=try parseSearch("<div class='book'><h2>雨后的花园</h2><span class='author'>奈芙</span><a href='/book/1'>阅读</a></div>",source:source,page:URL(string:"https://example.org/search")!)
        guard hits.first?.title=="雨后的花园",hits.first?.url.absoluteString=="https://example.org/book/1" else{throw ReaderError.message("搜索规则自测失败")}
        let doc=try SwiftSoup.parse("<article><p>晨光落在窗台。</p><p>故事开始了。</p></article>")
        let content=try SourceCSS.body(doc,"article")
        guard content.contains("晨光落在窗台") && content.contains("故事开始了") else{throw ReaderError.message("正文规则自测失败")}
        return "通过：JSON 导入、CSS 搜索结果提取、相对链接解析、正文提取。未联网。"
    }
}
extension LibraryStore {
    @MainActor func cacheRemote(_ hit:SourceHit, chapters new:[Chapter], cover:Data?) throws -> Book {
        guard !new.isEmpty else{throw ReaderError.message("没有成功缓存的章节")}
        let existing=books.first(where:{$0.sourceKey==hit.id})
        var value=existing ?? Book(title:hit.title,author:hit.author,format:"web",original:"",category:"在线缓存",sourceKey:hit.id)
        let old=existing.map{chapters($0)} ?? []
        let oldPosition=old.indices.contains(value.position) ? old[value.position].id : nil
        let oldBookmarks=Set(value.bookmarks.compactMap{old.indices.contains($0) ? old[$0].id : nil})
        var byURL:[String:Chapter]=[:]
        for c in old{if let url=c.remoteURL{byURL[url]=c}}
        for c in new{
            if let url=c.remoteURL{
                var update=c
                if let previous=byURL[url]{update.id=previous.id}
                byURL[url]=update
            }
        }
        let merged=byURL.values.sorted{($0.remoteOrder ?? 0)<($1.remoteOrder ?? 0)}
        let dir=folder(value.id)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        try JSONEncoder().encode(merged).write(to:dir.appendingPathComponent("chapters.json"),options:.atomic)
        if value.cover==nil,let cover{value.cover=try? copyImage(cover)}
        value.count=merged.count
        if let oldPosition,let newIndex=merged.firstIndex(where:{$0.id==oldPosition}){value.position=newIndex}
        else{value.position=0;value.pageOffset=0}
        value.bookmarks=merged.indices.filter{oldBookmarks.contains(merged[$0].id)}
        if let idx=books.firstIndex(where:{$0.id==value.id}){books[idx]=value}else{books.insert(value,at:0)}
        save();return value
    }
}

// MARK: - Source management and online search UI
@MainActor final class SourceRepository: ObservableObject {
    let root: URL
    @Published var sources:[SourceSpec]=[]
    @Published var message:String?
    init(root:URL){
        self.root=root
        if let data=try? Data(contentsOf:root.appendingPathComponent("book-sources.json")),let values=try? JSONDecoder().decode([SourceSpec].self,from:data){sources=values}
    }
    func save(){do{try JSONEncoder().encode(sources).write(to:root.appendingPathComponent("book-sources.json"),options:.atomic)}catch{message=error.localizedDescription}}
    func merge(_ data:Data,replacing:UUID?=nil)throws{
        let (items,skipped)=try SourceJSON.read(data)
        var added=0;var updated=0
        if let replacing,items.count==1,let i=sources.firstIndex(where:{$0.id==replacing}){var v=items[0];v.id=replacing;sources[i]=v;save();message=v.unsupported ?? "已更新书源。";return}
        for var s in items {
            if let i=sources.firstIndex(where:{$0.base==s.base && $0.name==s.name}){s.id=sources[i].id;sources[i]=s;updated+=1}
            else{sources.append(s);added+=1}
        }
        save()
        message="新增 \(added) 个，更新 \(updated) 个，跳过 \(skipped) 个。\n其中 \(items.filter{$0.unsupported != nil}.count) 个规则暂不兼容，已自动停用。"
    }
    func exported()throws->URL{
        let url=root.appendingPathComponent("Naifu-BookSources.json")
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        try encoder.encode(sources).write(to:url,options:.atomic);return url
    }
    func enable(_ id:UUID,_ on:Bool){guard let i=sources.firstIndex(where:{$0.id==id}),sources[i].unsupported==nil else{return};sources[i].enabled=on;save()}
    func remove(_ id:UUID){sources.removeAll{$0.id==id};save()}
}
@MainActor struct SourcesView:View {
    @EnvironmentObject var store:LibraryStore
    @StateObject private var repo:SourceRepository
    let open:(Book)->Void
    @State private var query=""
    @State private var hits:[SourceHit]=[]
    @State private var selected:SourceHit?
    @State private var manager=false
    @State private var direct=false
    @State private var directURL=""
    @State private var busy=false
    @State private var progress=""
    @State private var note=""
    @State private var searchTask:Task<Void,Never>?
    init(root:URL,open:@escaping(Book)->Void){_repo=StateObject(wrappedValue:SourceRepository(root:root));self.open=open}
    var enabled:[SourceSpec]{repo.sources.filter{$0.enabled && $0.unsupported==nil}}
    var body:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:18){
                HStack(spacing:12){
                    VStack(alignment:.leading,spacing:5){
                        Text("在线找书").font(.title2.bold())
                        Text("已启用 \(enabled.count) 个书源").font(.caption).foregroundStyle(.secondary)
                    };Spacer()
                    Button{manager=true}label:{Label("书源管理",systemImage:"square.stack.3d.up").padding(11).glassCard()}.buttonStyle(.plain)
                }
                VStack(alignment:.leading,spacing:12){
                    HStack{Image(systemName:"magnifyingglass");TextField("搜索书名或作者",text:$query).submitLabel(.search).onSubmit{startSearch()};if !query.isEmpty{Button{query=""}label:{Image(systemName:"xmark.circle.fill")}}}
                    HStack{
                        Button{startSearch()}label:{Label("搜索书源",systemImage:"magnifyingglass").frame(maxWidth:.infinity)}.buttonStyle(.borderedProminent).disabled(busy || query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || enabled.isEmpty)
                        Button("导入电子书链接"){direct=true}.buttonStyle(.bordered).disabled(busy)
                    }
                }.padding(18).glassCard()
                if busy{HStack{ProgressView();Text(progress).font(.caption);Spacer();Button("取消"){searchTask?.cancel()}}.padding(12).glassCard()}
                if !note.isEmpty{Text(note).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)}
                if enabled.isEmpty{
                    VStack(spacing:11){
                        Image(systemName:"globe.asia.australia").font(.system(size:46,weight:.ultraLight)).foregroundStyle(store.prefs.palette.1)
                        Text("先导入一个书源").font(.headline)
                        Text("可从文件、链接或粘贴 JSON 导入。支持普通 HTTPS 网页与基础 CSS 规则，不包含预置盗版书源。").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("管理书源"){manager=true}.buttonStyle(.borderedProminent)
                    }.frame(maxWidth:.infinity).padding(25).glassCard()
                }
                if !hits.isEmpty{
                    Text("搜索结果 · \(hits.count)").font(.headline)
                    ForEach(hits){hit in
                        Button{selected=hit}label:{
                            HStack(alignment:.top,spacing:12){
                                RoundedRectangle(cornerRadius:9).fill(LinearGradient(colors:[store.prefs.palette.1.opacity(0.9),store.prefs.palette.1.opacity(0.35)],startPoint:.topLeading,endPoint:.bottomTrailing)).overlay(Image(systemName:"book.closed").font(.title2).foregroundStyle(.white)).frame(width:51,height:70)
                                VStack(alignment:.leading,spacing:6){
                                    Text(hit.title).font(.headline).foregroundStyle(.primary)
                                    if !hit.author.isEmpty{Text(hit.author).font(.caption).foregroundStyle(.secondary)}
                                    Text(hit.source.name).font(.caption).foregroundStyle(store.prefs.palette.1)
                                    if !hit.summary.isEmpty{Text(hit.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)}
                                };Spacer()
                                Image(systemName:"chevron.right").foregroundStyle(.secondary)
                            }.padding(14).glassCard()
                        }.buttonStyle(.plain)
                    }
                }
            }.padding(24).frame(maxWidth:950)
        }
        .sheet(isPresented:$manager){SourceManagerView(repo:repo).environmentObject(store)}
        .sheet(item:$selected){hit in RemoteBookView(hit:hit){book in selected=nil;DispatchQueue.main.asyncAfter(deadline:.now()+0.35){open(book)}}.environmentObject(store)}
        .alert("通过链接导入电子书",isPresented:$direct){
            TextField("https://…/book.epub",text:$directURL).textInputAutocapitalization(.never)
            Button("导入"){importURL()}
            Button("取消",role:.cancel){}
        }message:{Text("HTTPS EPUB、TXT、PDF 等直接下载链接。仅导入你有权获取的文件。")}
        .onDisappear{searchTask?.cancel()}
    }
    func startSearch(){
        let key=query.trimmingCharacters(in:.whitespacesAndNewlines);guard !key.isEmpty,!enabled.isEmpty,!busy else{return}
        busy=true;hits=[];note=""
        // Sequential, capped search avoids hammering user-provided sites.
        let targets=Array(enabled.prefix(20))
        searchTask=Task{
            var failures:[String]=[]
            for source in targets{
                if Task.isCancelled{break}
                progress="正在查询 \(source.name)…"
                do{let values=try await SourceEngine.search(key,in:source);if Task.isCancelled{break};hits.append(contentsOf:values)}
                catch{if !Task.isCancelled{failures.append(source.name+"："+error.localizedDescription)}}
            }
            note=Task.isCancelled ? "搜索已取消。" : "搜索完成，共 \(hits.count) 条结果。"
            if enabled.count>20{note+=" 本次最多查询 20 个启用书源。"}
            if !failures.isEmpty{note+="\n"+failures.prefix(5).joined(separator:"\n")}
            busy=false;progress=""
        }
    }
    func importURL(){
        let value=directURL.trimmingCharacters(in:.whitespacesAndNewlines);guard !value.isEmpty else{return}
        busy=true;progress="正在下载电子书…";note=""
        searchTask=Task{
            do{
                let url=try SourceNetwork.base(value)
                let ext=url.pathExtension.lowercased()
                guard BookParser.supported.contains(ext) else{throw ReaderError.message("链接需要直接指向受支持的文件，例如 .epub 或 .txt")}
                let data=try await SourceNetwork.get(url,limit:80_000_000)
                let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
                defer{try? FileManager.default.removeItem(at:dir)}
                let name=url.lastPathComponent.isEmpty ? "下载."+ext:url.lastPathComponent
                let file=dir.appendingPathComponent(name)
                try data.write(to:file,options:.atomic)
                let before=store.books.count
                await store.importBook(file)
                note=store.books.count>before ? "电子书已保存到本地书架。":"导入没有成功，请检查格式。"
            }catch{note=error.localizedDescription}
            busy=false;progress=""
        }
    }
}
@MainActor struct SourceManagerView:View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.dismiss) var dismiss
    @ObservedObject var repo:SourceRepository
    @State private var file=false
    @State private var linkSheet=false
    @State private var pasteSheet=false
    @State private var url=""
    @State private var json=""
    @State private var busy=false
    @State private var backup:URL?
    @State private var edit:SourceSpec?
    var body:some View{
        NavigationStack{
            List{
                Section{
                    Button{file=true}label:{Label("从 JSON 文件导入",systemImage:"doc.badge.plus")}
                    Button{linkSheet=true}label:{Label("从 HTTPS 链接导入",systemImage:"link")}
                    Button{json="";pasteSheet=true}label:{Label("粘贴书源 JSON",systemImage:"doc.on.clipboard")}
                    Button{json=example;pasteSheet=true}label:{Label("查看书源模板",systemImage:"doc.text")}
                    Button{do{backup=try repo.exported()}catch{repo.message=error.localizedDescription}}label:{Label("生成备份",systemImage:"square.and.arrow.up")}
                    if let backup{ShareLink(item:backup){Label("导出书源备份",systemImage:"square.and.arrow.up")}}
                    Button("规则引擎自测"){do{repo.message=try SourceEngine.demoTest()}catch{repo.message=error.localizedDescription}}
                    if busy{ProgressView("正在导入…")}
                }header:{Text("导入与备份")}footer:{Text("支持基础 CSS/Legado JSON，禁用脚本、登录规则、跨域链接等高级行为。只对手动启用的书源发出请求。")}
                Section("已导入 \(repo.sources.count) 个"){
                    ForEach(repo.sources){s in
                        VStack(alignment:.leading,spacing:7){
                            Toggle(s.name,isOn:Binding(get:{repo.sources.first(where:{$0.id==s.id})?.enabled ?? false},set:{repo.enable(s.id,$0)})).disabled(s.unsupported != nil)
                            Text(s.base).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            if !s.group.isEmpty{Text(s.group).font(.caption).foregroundStyle(.secondary)}
                            if let reason=s.unsupported{Text(reason).font(.caption).foregroundStyle(.orange)}
                            HStack{Button("查看 / 编辑"){edit=s;json=editableJSON(s);pasteSheet=true}.buttonStyle(.borderless);Spacer();Button(role:.destructive){repo.remove(s.id)}label:{Image(systemName:"trash")}.buttonStyle(.borderless)}
                        }
                    }
                }
            }.navigationTitle("书源管理").toolbar{ToolbarItem(placement:.confirmationAction){Button("完成"){dismiss()}}}
            .fileImporter(isPresented:$file,allowedContentTypes:[.json,.plainText],allowsMultipleSelection:true){result in
                do{
                    let urls=try result.get()
                    for file in urls{
                        let access=file.startAccessingSecurityScopedResource();defer{if access{file.stopAccessingSecurityScopedResource()}}
                        let size=try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
                        guard size<=2_000_000 else{throw ReaderError.message("书源文件超过 2MB")}
                        try repo.merge(Data(contentsOf:file))
                    }
                }catch{repo.message=error.localizedDescription}
            }
            .alert("导入书源网址",isPresented:$linkSheet){TextField("https://…/sources.json",text:$url).textInputAutocapitalization(.never);Button("导入"){Task{await importLink()}};Button("取消",role:.cancel){}}message:{Text("请输入 JSON 文件的 HTTPS 链接。")}
            .sheet(isPresented:$pasteSheet,onDismiss:{edit=nil}){
                NavigationStack{
                    VStack(alignment:.leading,spacing:12){
                        Text("输入或粘贴 JSON 规则。模板中的 example.org 只是示例，不是可用小说网站。").font(.caption).foregroundStyle(.secondary)
                        TextEditor(text:$json).font(.system(.footnote,design:.monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled().border(.secondary.opacity(0.25))
                        Button("保存书源"){do{try repo.merge(Data(json.utf8),replacing:edit?.id);pasteSheet=false}catch{repo.message=error.localizedDescription}}.buttonStyle(.borderedProminent)
                    }.padding(18).navigationTitle("书源 JSON").toolbar{ToolbarItem(placement:.cancellationAction){Button("关闭"){pasteSheet=false}}}
                }
            }
            .alert("书源提示",isPresented:Binding(get:{repo.message != nil},set:{if !$0{repo.message=nil}})){Button("好"){repo.message=nil}}message:{Text(repo.message ?? "")}
        }
    }
    func importLink()async{
        busy=true;defer{busy=false}
        do{let address=try SourceNetwork.base(url);try repo.merge(await SourceNetwork.get(address,limit:2_000_000))}
        catch{repo.message=error.localizedDescription}
    }
    func editableJSON(_ s:SourceSpec)->String{
        let item:[String:Any]=[
            "bookSourceName":s.name,"bookSourceUrl":s.base,"bookSourceGroup":s.group,"enabled":s.enabled,"searchUrl":s.searchURL,
            "ruleSearch":["bookList":s.resultList,"name":s.titleRule,"author":s.authorRule,"bookUrl":s.detailLink,"coverUrl":s.coverRule,"intro":s.descriptionRule],
            "ruleBookInfo":["tocUrl":s.tocLink],
            "ruleToc":["chapterList":s.chapterList,"chapterName":s.chapterTitle,"chapterUrl":s.chapterLink],
            "ruleContent":["content":s.contentRule,"nextContentUrl":s.nextPageRule]
        ]
        guard let data=try? JSONSerialization.data(withJSONObject:item,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])else{return ""}
        return String(data:data,encoding:.utf8) ?? ""
    }
    var example:String{
        """
        {
          "bookSourceName": "我的书源",
          "bookSourceUrl": "https://example.org/",
          "searchUrl": "/search?q={{key}}",
          "ruleSearch": {
            "bookList": ".book",
            "name": "h2@text",
            "author": ".author@text",
            "bookUrl": "a@href",
            "coverUrl": "img@src"
          },
          "ruleBookInfo": {"tocUrl": "a.toc@href"},
          "ruleToc": {
            "chapterList": "a.chapter",
            "chapterName": "@text",
            "chapterUrl": "@href"
          },
          "ruleContent": {"content": "article"}
        }
        """
    }
}
@MainActor struct RemoteBookView:View{
    @EnvironmentObject var store:LibraryStore
    @Environment(\.dismiss) var dismiss
    let hit:SourceHit
    let open:(Book)->Void
    @State private var chapters:[RemoteChapter]=[]
    @State private var selected=Set<String>()
    @State private var busy=false
    @State private var message=""
    @State private var progress=0
    @State private var work:Task<Void,Never>?
    @State private var start=1
    @State private var end=10
    @State private var completed:Book?
    @State private var consent=false
    var body:some View{
        NavigationStack{
            List{
                Section{
                    Text(hit.title).font(.title2.bold())
                    if !hit.author.isEmpty{Text(hit.author).foregroundStyle(.secondary)}
                    if !hit.summary.isEmpty{Text(hit.summary).font(.subheadline)}
                    Link("查看原网站",destination:hit.url)
                }
                Section("离线缓存"){
                    if let existing=store.books.first(where:{$0.sourceKey==hit.id}){Button("打开已缓存的 \(existing.count) 章"){open(existing)}}
                    if !chapters.isEmpty{
                        Stepper("起始章节：\(start)",value:$start,in:1...max(1,chapters.count))
                        Stepper("结束章节：\(end)",value:$end,in:1...max(1,chapters.count))
                        Button("选择这一段（最多30章）"){
                            let lo=min(start,end)-1,hi=min(max(start,end)-1,lo+29)
                            if chapters.indices.contains(lo),chapters.indices.contains(hi){selected=Set(chapters[lo...hi].map(\.id))}
                        }
                        Toggle("我有权下载选中的章节",isOn:$consent)
                        Button("缓存选中的 \(selected.count) 章"){cache()}.buttonStyle(.borderedProminent).disabled(busy || selected.isEmpty || selected.count>30 || !consent)
                    }
                    if busy{ProgressView(value:chapters.isEmpty ? 0:Double(progress),total:Double(max(1,selected.count)));Button("停止",role:.cancel){work?.cancel()}}
                    if !message.isEmpty{Text(message).font(.caption).textSelection(.enabled)}
                    if let completed{Button("开始离线阅读"){open(completed)}.buttonStyle(.borderedProminent)}
                }
                Section("目录 · \(chapters.count) 章"){
                    ForEach(chapters){chapter in
                        Button{if selected.contains(chapter.id){selected.remove(chapter.id)}else if selected.count<30{selected.insert(chapter.id)}}label:{HStack{Text(chapter.title).foregroundStyle(.primary);Spacer();Image(systemName:selected.contains(chapter.id) ? "checkmark.circle.fill":"circle")}}.buttonStyle(.plain).disabled(busy)
                    }
                }
            }.navigationTitle("书籍详情").toolbar{ToolbarItem(placement:.cancellationAction){Button("关闭"){dismiss()}}}
            .onAppear{if chapters.isEmpty{load()}}
            .onDisappear{work?.cancel()}
        }
    }
    func load(){
        busy=true;message="正在加载目录…"
        work=Task{do{chapters=try await SourceEngine.catalog(hit);selected=Set(chapters.prefix(10).map(\.id));end=min(10,chapters.count);message="请选择要缓存的章节。"}catch{message=error.localizedDescription};busy=false}
    }
    func cache(){
        guard consent,!busy,selected.count<=30 else{return}
        let targets=chapters.filter{selected.contains($0.id)};guard !targets.isEmpty else{return}
        busy=true;progress=0;message="正在缓存章节…";completed=nil
        work=Task{
            var parsed:[Chapter]=[];var errors:[String]=[]
            for c in targets{
                if Task.isCancelled{break}
                do{parsed.append(try await SourceEngine.chapter(c,source:hit.source))}
                catch{if !Task.isCancelled{errors.append(c.title+"："+error.localizedDescription)}}
                progress+=1
                if !Task.isCancelled{try? await Task.sleep(nanoseconds:350_000_000)}
            }
            var cover:Data?
            if let url=hit.cover,!Task.isCancelled{cover=try? await SourceNetwork.get(url,limit:2_000_000)}
            if !parsed.isEmpty{
                do{completed=try store.cacheRemote(hit,chapters:parsed,cover:cover);message="已缓存 \(parsed.count) 章，可断网阅读。"}
                catch{message=error.localizedDescription}
            }else{message=Task.isCancelled ? "已取消，没有新增章节。":"没有成功缓存的章节。"}
            if !errors.isEmpty{message+="\n失败 \(errors.count) 章："+errors.prefix(3).joined(separator:"\n")}
            busy=false
        }
    }
}

struct ReadingCalendar:View{
    @EnvironmentObject var store:LibraryStore
    @State private var monthOffset=0
    @State private var selected:String?
    var month:Date{Calendar.current.date(byAdding:.month,value:monthOffset,to:Date()) ?? Date()}
    var start:Date{Calendar.current.dateInterval(of:.month,for:month)?.start ?? month}
    var slots:[Date?]{
        let cal=Calendar.current
        let weekday=cal.component(.weekday,from:start)
        let pad=(weekday+5)%7
        let count=cal.range(of:.day,in:.month,for:start)?.count ?? 30
        return Array<Date?>(repeating:nil,count:pad)+(0..<count).map{cal.date(byAdding:.day,value:$0,to:start)}
    }
    var monthLabel:String{let f=DateFormatter();f.dateFormat="yyyy年M月";return f.string(from:month)}
    var body:some View{
        VStack(alignment:.leading,spacing:14){
            HStack{Text("阅读打卡").font(.headline);Spacer();Button{monthOffset-=1;selected=nil}label:{Image(systemName:"chevron.left")};Text(monthLabel).font(.subheadline.monospacedDigit());Button{monthOffset+=1;selected=nil}label:{Image(systemName:"chevron.right")}.disabled(monthOffset>=0)}
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:5),count:7),spacing:7){
                ForEach(["一","二","三","四","五","六","日"],id:\.self){Text($0).font(.caption).foregroundStyle(.secondary)}
                ForEach(slots.indices,id:\.self){i in
                    if let date=slots[i]{
                        let key=dayKey(date)
                        let total=store.days.first(where:{$0.id==key}).map{$0.reading+$0.listening} ?? 0
                        Button{selected=key}label:{Text("\(Calendar.current.component(.day,from:date))").font(.subheadline.monospacedDigit()).frame(maxWidth:.infinity,minHeight:32).background(total>0 ? store.prefs.palette.1.opacity(0.30):Color.secondary.opacity(0.06),in:RoundedRectangle(cornerRadius:8)).overlay(RoundedRectangle(cornerRadius:8).stroke(selected==key ? store.prefs.palette.1:Color.clear,lineWidth:2))}
                            .buttonStyle(.plain).accessibilityLabel("\(key) \(duration(total))")
                    }else{Color.clear.frame(height:32)}
                }
            }
            if let selected{let day=store.days.first(where:{$0.id==selected});Text("\(selected) · 阅读 \(duration(day?.reading ?? 0)) · 听书 \(duration(day?.listening ?? 0))").font(.caption)}
            else{Text("点选日期查看当天时长。有颜色表示当天有阅读或听书记录。").font(.caption).foregroundStyle(.secondary)}
        }.padding(20).glassCard()
    }
}
