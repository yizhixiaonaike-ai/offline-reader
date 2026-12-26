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

// MARK: - Library and statistics
@main struct NaifuReaderApp: App {
    @StateObject private var store = LibraryStore()
    var body: some Scene {
        WindowGroup {
            HomeView().environmentObject(store).tint(store.prefs.palette.1)
                .preferredColorScheme(store.prefs.theme == "纯黑夜间" ? .dark : .light)
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("--naifu-smoke-test") {
                        await store.runImportSmokeTest()
                    }
                    #endif
                }
        }
    }
}

#if DEBUG
extension LibraryStore {
    @MainActor func runImportSmokeTest() async {
        let documents = root.deletingLastPathComponent()
        let file = documents.appendingPathComponent("NaifuImportSmoke.epub")
        let receipt = documents.appendingPathComponent("naifu-smoke-result.json")
        var result:[String:String] = [:]
        if let book = await importBook(file) {
            let content=chapters(book)
            if book.title=="奈芙导入测试" && content.count==2 &&
                content.first?.text.contains("第一章测试正文") == true {
                update(book.id){ $0.position=1; $0.layout=BookLayout(Preferences()) }
                let reopened=LibraryStore()
                if reopened.book(book.id)?.position==1 && reopened.book(book.id)?.layout != nil &&
                    reopened.chapters(book).count==2 {
                    result=["status":"passed","detail":"EPUB解析、书架持久化、章节与阅读位置保存"]
                } else { result=["status":"failed","detail":"书架或阅读位置持久化失败"] }
            } else { result=["status":"failed","detail":"书名、章节数或正文和预期不符"] }
        } else { result=["status":"failed","detail":error ?? "import failed"] }
        if let data=try? JSONSerialization.data(withJSONObject:result){try? data.write(to:receipt,options:.atomic)}
    }
}
#endif
enum HomeTab: String, CaseIterable {
    case books = "书架", sources = "找书", stats = "统计", style = "主题", settings = "设置"
    var icon: String { switch self { case .books: return "books.vertical"; case .sources: return "globe.asia.australia"; case .stats: return "chart.bar.xaxis"; case .style: return "paintpalette"; case .settings: return "gearshape" } }
}
// Use a native document picker in copy mode, so file-provider access
// is completed before ebook parsing starts.
struct BookDocumentPicker: UIViewControllerRepresentable {
    let allowsMultipleSelection: Bool
    let onPick: ([URL]) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let supportedTypes = BookParser.supported.compactMap { UTType(filenameExtension: $0) }
        // .data lets file providers expose EPUB even when they label it as a generic ZIP/data file.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: supportedTypes + [.data], asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        let onCancel: () -> Void
        init(onPick: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}

struct HomeView: View {
    @EnvironmentObject var store: LibraryStore
    @State private var tab: HomeTab = .books
    @State private var importer = false
    @State private var pickerAllowsMultiple = false
    @State private var pendingImportURLs: [URL] = []
    @State private var pendingImportErrors: [String] = []
    @State private var importStatus = ""
    @State private var importResult = ""
    @AppStorage("naifu.shelfList") private var listStyle = false
    @State private var importing = false
    @State private var selected: Book?
    @State private var detail: Book?
    @State private var query = ""
    @State private var category = "全部"
    @State private var sort = "最近阅读"
    @State private var pendingDelete: Book?
    var visible: [Book] {
        var b = store.books.filter { (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.author.localizedCaseInsensitiveContains(query)) && (category == "全部" || $0.category == category) }
        if sort == "书名" { b.sort {$0.title.localizedStandardCompare($1.title) == .orderedAscending} }
        else { b.sort {$0.lastOpened > $1.lastOpened} }
        return b
    }
    var body: some View {
        ZStack {
            nativeTabs
            if importing {
                ZStack {
                    Color.black.opacity(0.12).ignoresSafeArea()
                    VStack(spacing:14) {
                        ProgressView().controlSize(.large)
                        Text(importStatus).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                    }.padding(24).frame(maxWidth:280).readerGlass()
                }.accessibilityAddTraits(.isModal)
            }
        }
        .sheet(isPresented:$importer) {
            BookDocumentPicker(allowsMultipleSelection:pickerAllowsMultiple, onPick:{ urls in
                // Copy while the provider grant is still active, before the picker is dismissed.
                // Start the import directly here: sheet onDismiss closures capture stale
                // @State values from when the sheet was presented, so pending URLs
                // read there are always empty and the import silently never happens.
                var staged: [URL] = []
                var errors: [String] = []
                for url in urls {
                    do { staged.append(try LibraryStore.stagePickedBook(url)) }
                    catch { errors.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
                }
                importer = false
                if staged.isEmpty {
                    if !errors.isEmpty { store.error = errors.joined(separator:"\n") }
                } else {
                    DispatchQueue.main.async { startImport(staged, staged:true, initialErrors:errors) }
                }
            }, onCancel:{
                importer = false
            })
        }
        .onOpenURL { url in
            // Books shared/opened into the app from Files, WeChat, browsers, etc.
            tab = .books
            startImport([url])
        }
        .fullScreenCover(item:$selected) { book in ReaderScreen(book:book).environmentObject(store) }
        .sheet(item:$detail) { book in BookDetail(id:book.id).environmentObject(store) }
        .alert("无法完成操作",isPresented:Binding(get:{store.error != nil},set:{if !$0 {store.error = nil}})) { Button("好"){store.error = nil} } message: {Text(store.error ?? "")}
        .confirmationDialog("删除这本书及其本地阅读记录？",isPresented:Binding(get:{pendingDelete != nil},set:{if !$0 {pendingDelete = nil}}),titleVisibility:.visible) {
            Button("删除",role:.destructive) { if let b = pendingDelete { store.remove(b) }; pendingDelete = nil }
            Button("取消",role:.cancel) {pendingDelete = nil}
        }
    }
    private var nativeTabs: some View {
        TabView(selection:$tab) {
            page(.books) { adaptiveShelf }
                .tabItem { Label(HomeTab.books.rawValue,systemImage:HomeTab.books.icon) }.tag(HomeTab.books)
            page(.sources) { SourcesView(root:store.root) { book in selected=book } }
                .tabItem { Label(HomeTab.sources.rawValue,systemImage:HomeTab.sources.icon) }.tag(HomeTab.sources)
            page(.stats) { StatisticsView() }
                .tabItem { Label(HomeTab.stats.rawValue,systemImage:HomeTab.stats.icon) }.tag(HomeTab.stats)
            page(.style) { ThemeView() }
                .tabItem { Label(HomeTab.style.rawValue,systemImage:HomeTab.style.icon) }.tag(HomeTab.style)
            page(.settings) { SettingsView() }
                .tabItem { Label(HomeTab.settings.rawValue,systemImage:HomeTab.settings.icon) }.tag(HomeTab.settings)
        }
    }
    private func page<Content:View>(_ kind:HomeTab, @ViewBuilder content: ()->Content) -> some View {
        NavigationStack {
            ZStack { Backdrop(); content() }
                .navigationTitle(kind.rawValue)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if kind == .books {
                        ToolbarItem(placement:.topBarTrailing) {
                            Menu {
                                Button { openBookPicker() } label:{ Label("导入一本书",systemImage:"doc") }
                                Button { openBookPicker(multiple:true) } label:{ Label("批量导入",systemImage:"doc.on.doc") }
                                Button { importFromDocuments() } label:{ Label("从应用文件夹导入",systemImage:"folder") }
                            } label:{ Image(systemName:"plus").font(.body.weight(.semibold)) }
                                .disabled(importing).accessibilityLabel("导入书籍")
                        }
                        if !store.books.isEmpty {
                            ToolbarItem(placement:.topBarLeading) {
                                Button { listStyle.toggle() } label:{ Image(systemName:listStyle ? "square.grid.2x2" : "list.bullet") }
                                    .accessibilityLabel(listStyle ? "网格视图" : "列表视图")
                            }
                        }
                    }
                }
        }
    }
    private func openBookPicker(multiple: Bool = false) {
        guard !importing else { return }
        pendingImportURLs = []
        pickerAllowsMultiple = multiple
        importer = true
    }
    private func startImport(_ urls: [URL], staged: Bool = false, initialErrors:[String] = []) {
        guard !urls.isEmpty, !importing else { return }
        importing = true
        importResult = ""
        importStatus = "正在准备导入…"
        Task { @MainActor in
            var errors = initialErrors
            var count = 0
            defer {
                importing = false
                importResult = count > 0 ? "成功导入 \(count) 本书" : ""
                if !errors.isEmpty { store.error = errors.joined(separator:"\n") }
            }
            for (index,url) in urls.enumerated() {
                importStatus = "正在导入 \(index+1)/\(urls.count)\n\(url.lastPathComponent)"
                if await store.importBook(url) != nil { count += 1 }
                else if let error = store.error { errors.append(error); store.error = nil }
                if staged { try? FileManager.default.removeItem(at:url.deletingLastPathComponent()) }
            }
        }
    }
    private func importFromDocuments() {
        do {
            let documents = store.root.deletingLastPathComponent()
            let files = try FileManager.default.contentsOfDirectory(at:documents, includingPropertiesForKeys:[.isRegularFileKey], options:[.skipsHiddenFiles])
            let books = files.filter { url in
                BookParser.supported.contains(url.pathExtension.lowercased()) &&
                (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true
            }
            guard !books.isEmpty else {
                store.error = "请在「文件」App 的「我的 iPad」中找到阅读器文件夹，把 EPUB 等书籍复制到文件夹最外层，再点击此按钮。"
                return
            }
            startImport(books)
        } catch { store.error = error.localizedDescription }
    }
    var adaptiveShelf: some View {
        shelf
    }
    var shelf: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:24) {
                if !importResult.isEmpty {
                    Label(importResult,systemImage:"checkmark.circle.fill")
                        .font(.subheadline).foregroundStyle(.green)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .padding(.vertical,8)
                }
                if store.books.isEmpty {
                    ContentUnavailableView {
                        Label("书架为空",systemImage:"books.vertical")
                    } description: {
                        Text("导入一本本地电子书，即可开始阅读。")
                    } actions: {
                        Button { openBookPicker() } label: { Label("导入书籍",systemImage:"plus") }
                            .buttonStyle(.borderedProminent).disabled(importing)
                        Button("从应用文件夹导入") { importFromDocuments() }.font(.subheadline)
                    }
                    .frame(minHeight:320)
                } else {
                    if query.isEmpty, category == "全部",
                       let recent = store.books.filter({$0.reading > 0 || $0.position > 0 || $0.pageOffset > 0}).max(by:{$0.lastOpened < $1.lastOpened}) {
                        VStack(alignment:.leading,spacing:12) {
                            Text("继续阅读").font(.headline)
                            Button { selected=recent } label:{
                                HStack(spacing:16) {
                                    Cover(book:recent).frame(width:70)
                                    VStack(alignment:.leading,spacing:8) {
                                        Text(recent.title).font(.headline).lineLimit(2).foregroundStyle(.primary)
                                        if !recent.author.isEmpty { Text(recent.author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                                        ProgressView(value:Double(recent.position),total:Double(max(1,recent.count)))
                                        Text("第 \(recent.position+1) / \(recent.count) 章").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength:4)
                                    Image(systemName:"arrow.right.circle.fill").font(.title2)
                                }.padding(16).glassCard()
                            }.buttonStyle(.plain)
                        }
                    }
                    HStack(spacing:8) {
                        Text(category == "全部" ? "全部藏书" : category).font(.title3.weight(.semibold))
                        Text("\(visible.count) 本").font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength:0)
                        Menu {
                            Button("最近阅读"){sort = "最近阅读"}
                            Button("书名"){sort = "书名"}
                        } label:{ Image(systemName:"arrow.up.arrow.down").frame(width:44,height:44) }
                            .accessibilityLabel("排序")
                        Menu {
                            ForEach(["全部"] + Array(Set(store.books.map(\.category))).sorted(),id:\.self) { value in
                                Button(value){category = value}
                            }
                        } label:{Image(systemName:"line.3.horizontal.decrease.circle").frame(width:44,height:44)}
                            .accessibilityLabel("分类筛选")
                    }
                    HStack(spacing:10) {
                        Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜索书名或作者",text:$query)
                        if !query.isEmpty { Button {query = ""} label:{Image(systemName:"xmark.circle.fill")}.accessibilityLabel("清除搜索") }
                    }.padding(12).background(.thinMaterial,in:Capsule())
                    if visible.isEmpty {
                        ContentUnavailableView("没有匹配的书籍",systemImage:"magnifyingglass",description:Text("尝试其他关键词或分类。"))
                    } else if listStyle {
                        LazyVStack(spacing:12) {
                            ForEach(visible) { book in
                                HStack(spacing:14) {
                                    Button {selected=book} label:{Cover(book:book).frame(width:52)}.buttonStyle(.plain)
                                    Button {selected=book} label:{
                                        VStack(alignment:.leading,spacing:5) {
                                            Text(book.title).font(.headline).lineLimit(2).foregroundStyle(.primary)
                                            Text(book.author.isEmpty ? book.format.uppercased() : book.author).font(.caption).foregroundStyle(.secondary)
                                            Text("第 \(book.position+1) / \(book.count) 章").font(.caption2).foregroundStyle(.secondary)
                                        }.frame(maxWidth:.infinity,alignment:.leading)
                                    }.buttonStyle(.plain)
                                    Button {detail=book} label:{Image(systemName:"ellipsis").frame(width:44,height:44)}.accessibilityLabel("书籍详情")
                                }.padding(.vertical,6)
                            }
                        }
                    } else {
                        LazyVGrid(columns:[GridItem(.adaptive(minimum:115,maximum:174),spacing:18)],alignment:.leading,spacing:24) {
                            ForEach(visible) { book in
                                VStack(alignment:.leading,spacing:7) {
                                    Button {selected=book} label:{Cover(book:book)}.buttonStyle(.plain)
                                    HStack(alignment:.top,spacing:4) {
                                        Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2).frame(maxWidth:.infinity,alignment:.leading)
                                        Button {detail=book} label:{Image(systemName:"ellipsis").frame(minWidth:28,minHeight:28)}.accessibilityLabel("书籍详情")
                                    }
                                    Text(book.author.isEmpty ? book.format.uppercased() : book.author).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    ProgressView(value:Double(book.position),total:Double(max(1,book.count)))
                                    Text("第 \(book.position+1)/\(book.count) 章").font(.caption2).foregroundStyle(.secondary)
                                }.contextMenu {
                                    Button("书籍详情",systemImage:"info.circle"){detail=book}
                                    Button(role:.destructive){pendingDelete=book}label:{Label("删除",systemImage:"trash")}
                                }
                            }
                        }
                    }
                }
            }.padding(.horizontal,20).padding(.vertical,16).frame(maxWidth:1160)
        }
    }
}

struct BookDetail: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) var dismiss
    let id: UUID
    @State private var title = ""
    @State private var category = ""
    @State private var author = ""
    @State private var photo: PhotosPickerItem?
    @State private var file = false
    var body: some View {
        NavigationStack {
            Form {
                if let b = store.book(id) {
                    Section { HStack { Cover(book:b).frame(width:105); VStack(alignment:.leading,spacing:8) { Text(b.title).font(.headline); Text(b.format.uppercased()); Text("阅读 "+duration(b.reading)); Text("听书 "+duration(b.listening)) }.font(.subheadline) } }
                    Section("书籍资料") { TextField("书名",text:$title); TextField("作者",text:$author); TextField("分类",text:$category) }
                    Section("更换封面") { PhotosPicker("从相册选择",selection:$photo,matching:.images); Button("从文件选择"){file = true}; Button("恢复默认生成封面",role:.destructive){store.update(id){$0.cover = nil}} }
                }
            }.navigationTitle("书籍详情").toolbar { ToolbarItem(placement:.confirmationAction) { Button("保存"){store.update(id){$0.title = title.isEmpty ? $0.title : title; $0.author = author; $0.category = category.isEmpty ? "未分类" : category}; dismiss()} } }
            .onAppear {if let b = store.book(id){title=b.title; author=b.author; category=b.category}}
            .onChange(of:photo) { _ in Task { if let data = try? await photo?.loadTransferable(type:Data.self) { setCover(data) } } }
            .fileImporter(isPresented:$file,allowedContentTypes:[.image]) { result in if case .success(let url) = result { let a = url.startAccessingSecurityScopedResource(); defer {if a {url.stopAccessingSecurityScopedResource()}}; if let d = try? Data(contentsOf:url){setCover(d)} } }
        }
    }
    func setCover(_ data:Data) { do {let name = try store.copyImage(data); store.update(id){$0.cover=name}} catch {store.error=error.localizedDescription} }
}
struct StatisticsView: View {
    @EnvironmentObject var store:LibraryStore
    @State private var period = 7
    var recent: [ReadingDay] {
        (0..<period).reversed().map { offset in
            let date = Calendar.current.date(byAdding:.day,value:-offset,to:Date()) ?? Date()
            let key = dayKey(date); return store.days.first(where:{$0.id == key}) ?? ReadingDay(id:key)
        }
    }
    var streak: Int {
        var count=0
        for i in 0..<3660 {
            let key=dayKey(Calendar.current.date(byAdding:.day,value:-i,to:Date()) ?? Date())
            if store.days.contains(where:{$0.id == key && $0.reading+$0.listening>0}) {count+=1}
            else if i > 0 {break}
        }
        return count
    }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                HStack(spacing:12) {
                    metric("累计阅读",duration(store.days.reduce(0){$0+$1.reading}),"book")
                    metric("累计听书",duration(store.days.reduce(0){$0+$1.listening}),"headphones")
                }
                HStack(spacing:12) {metric("今日阅读",duration(store.days.first(where:{$0.id==dayKey()})?.reading ?? 0),"sun.max"); metric("连续阅读","\(streak) 天","flame")}
                VStack(alignment:.leading,spacing:15) {
                    HStack {Text("阅读趋势").font(.headline); Spacer(); Picker("周期",selection:$period){Text("7天").tag(7);Text("30天").tag(30)}.pickerStyle(.segmented).frame(width:140)}
                    Text(duration(recent.reduce(0){$0+$1.reading+$1.listening})+" · 阅读与听书").font(.caption).foregroundStyle(.secondary)
                    let maxTime = max(1,recent.map{$0.reading+$0.listening}.max() ?? 1)
                    HStack(alignment:.bottom,spacing:period==7 ? 10:3) {
                        ForEach(recent) { day in
                            VStack(spacing:4) {
                                Spacer(minLength:0)
                                VStack(spacing:0) {
                                    Rectangle().fill(store.prefs.palette.1.opacity(0.40)).frame(height:CGFloat(day.listening/maxTime)*105)
                                    Rectangle().fill(store.prefs.palette.1).frame(height:CGFloat(day.reading/maxTime)*105)
                                }.background(.secondary.opacity(0.12)).clipShape(RoundedRectangle(cornerRadius:4)).frame(minHeight:2)
                                if period==7 {Text(String(day.id.suffix(5))).font(.system(size:10)).lineLimit(1)}
                            }.accessibilityLabel("\(day.id) \(duration(day.reading+day.listening))")
                        }
                    }.frame(height:135)
                    HStack {Label("阅读",systemImage:"square.fill").foregroundStyle(store.prefs.palette.1);Label("听书",systemImage:"square.fill").foregroundStyle(store.prefs.palette.1.opacity(0.50))}.font(.caption)
                }.padding(20).glassCard()
                ReadingCalendar().environmentObject(store)
                Text("每本书的时间").font(.title2.bold())
                ForEach(store.books.sorted(by:{$0.reading+$0.listening > $1.reading+$1.listening})) { b in
                    HStack(spacing:13) {Cover(book:b).frame(width:45); VStack(alignment:.leading){Text(b.title).font(.headline).lineLimit(2);Text("阅读 \(duration(b.reading)) · 听书 \(duration(b.listening))").font(.caption).foregroundStyle(.secondary)};Spacer()}.padding(14).glassCard()
                }
            }.padding(24).frame(maxWidth:900)
        }
    }
    func metric(_ name:String,_ value:String,_ icon:String)->some View {
        VStack(alignment:.leading,spacing:10){Image(systemName:icon).foregroundStyle(store.prefs.palette.1);Text(name).font(.caption).foregroundStyle(.secondary);Text(value).font(.title3.bold()).minimumScaleFactor(0.65).lineLimit(1)}.frame(maxWidth:.infinity,alignment:.leading).padding(18).glassCard()
    }
}

// MARK: - Personalization
struct ThemeView: View {
    @EnvironmentObject var store:LibraryStore
    @State private var photo: PhotosPickerItem?
    @State private var file = false
    @State private var fontFile = false
    @State private var newName = ""
    let names = ["梦幻紫","奶油粉","复古纸张","护眼绿","纯黑夜间"]
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                Text("阅读主题").font(.title2.bold())
                LazyVGrid(columns:[GridItem(.adaptive(minimum:130),spacing:12)],spacing:12) {
                    ForEach(names,id:\.self){name in
                        Button {store.prefs.theme=name;store.prefs.textHex=nil;store.prefs.accentHex=nil;store.prefs.paperHex=nil;store.save()} label:{
                            let p = palette(name)
                            VStack(alignment:.leading,spacing:10){Text("奈芙").font(.system(size:27,design:.serif));Text("愿每一页都有好心情。").font(.caption).lineLimit(2);HStack{Text(name).font(.caption.bold());Spacer();if store.prefs.theme==name{Image(systemName:"checkmark.circle.fill")}}}
                                .foregroundStyle(p.2).padding(14).frame(maxWidth:.infinity,alignment:.leading).background(p.0,in:RoundedRectangle(cornerRadius:18)).overlay(RoundedRectangle(cornerRadius:18).stroke(p.1.opacity(0.5)))
                        }.buttonStyle(.plain)
                    }
                }
                VStack(alignment:.leading,spacing:14) {
                    Text("自定义背景").font(.headline)
                    if let image=store.image(store.prefs.background) { Image(uiImage:image).resizable().scaledToFill().frame(height:145).frame(maxWidth:.infinity).clipped().clipShape(RoundedRectangle(cornerRadius:14)) }
                    HStack {PhotosPicker(selection:$photo,matching:.images){Label("相册",systemImage:"photo")};Spacer();Button("文件"){file=true};Spacer();Button("移除"){store.prefs.background=nil;store.save()}}
                    slider("透明度",value:$store.prefs.opacity,range:0...1)
                    slider("模糊",value:$store.prefs.blur,range:0...30)
                    slider("亮度",value:$store.prefs.brightness,range:-0.5...0.5)
                }.padding(18).glassCard()
                VStack(alignment:.leading,spacing:14) {
                    HStack{Text("字体库").font(.headline);Spacer();Button("导入字体",systemImage:"plus"){fontFile=true}}
                    Picker("当前字体",selection:$store.prefs.font) { Text("系统字体").tag(""); ForEach(store.fonts){f in Text(f.name).font(.custom(f.name,size:16)).tag(f.name)} }
                    Text("支持 TTF、OTF 文件；字体保存在本机。").font(.caption).foregroundStyle(.secondary)
                    Text("山水总相逢，来日皆可期。").font(store.prefs.font.isEmpty ? .system(size:24) : .custom(store.prefs.font,size:24))
                }.padding(18).glassCard()
                VStack(alignment:.leading,spacing:12) {
                    Text("自定义文字颜色").font(.headline)
                    ColorPicker("文字颜色",selection:Binding(get:{store.prefs.ink},set:{c in
                        let ui=UIColor(c);var r:CGFloat=0,g:CGFloat=0,b:CGFloat=0,a:CGFloat=0
                        if ui.getRed(&r,green:&g,blue:&b,alpha:&a){store.prefs.textHex=String(format:"%02X%02X%02X",Int(r*255),Int(g*255),Int(b*255));store.save()}
                    }),supportsOpacity:false)
                    Button("使用主题默认文字颜色"){store.prefs.textHex=nil;store.save()}
                    ColorPicker("主题强调色",selection:Binding(get:{store.prefs.palette.1},set:{c in store.prefs.accentHex=colorHex(c);store.save()}),supportsOpacity:false)
                    ColorPicker("阅读底色",selection:Binding(get:{store.prefs.palette.0},set:{c in store.prefs.paperHex=colorHex(c);store.save()}),supportsOpacity:false)
                    Button("恢复主题默认配色"){store.prefs.accentHex=nil;store.prefs.paperHex=nil;store.prefs.textHex=nil;store.save()}
                    Divider()
                    Text("我的主题").font(.headline)
                    HStack{TextField("输入主题名",text:$newName);Button("保存"){if !newName.trimmingCharacters(in:.whitespaces).isEmpty{store.themes.append(SavedTheme(name:newName,preferences:store.prefs));newName="";store.save()}}}
                    ForEach(store.themes){t in HStack{Button(t.name){store.prefs=t.preferences;store.save()};Spacer();Button(role:.destructive){store.themes.removeAll{$0.id==t.id};store.save()}label:{Image(systemName:"trash")}}}
                }.padding(18).glassCard()
            }.padding(24).frame(maxWidth:800)
        }
        .onChange(of:photo){_ in Task{if let data=try? await photo?.loadTransferable(type:Data.self){background(data)}}}
        .fileImporter(isPresented:$file,allowedContentTypes:[.image]){result in if case .success(let url)=result{let access=url.startAccessingSecurityScopedResource();defer{if access{url.stopAccessingSecurityScopedResource()}};if let d=try? Data(contentsOf:url){background(d)}}}
        .fileImporter(isPresented:$fontFile,allowedContentTypes:[UTType(filenameExtension:"ttf") ?? .data,UTType(filenameExtension:"otf") ?? .data]) {result in if case .success(let url)=result {do{try store.addFont(url)}catch{store.error=error.localizedDescription}}}
        .onChange(of:store.prefs.font){_ in store.save()}
    }
    func colorHex(_ c:Color)->String? {
        let ui=UIColor(c);var r:CGFloat=0,g:CGFloat=0,b:CGFloat=0,a:CGFloat=0
        guard ui.getRed(&r,green:&g,blue:&b,alpha:&a) else{return nil}
        return String(format:"%02X%02X%02X",Int(r*255),Int(g*255),Int(b*255))
    }
    func palette(_ name:String)->(Color,Color,Color){var p=Preferences();p.theme=name;return p.palette}
    func background(_ data:Data){do{store.prefs.background=try store.copyImage(data);store.save()}catch{store.error=error.localizedDescription}}
    func slider(_ label:String,value:Binding<Double>,range:ClosedRange<Double>)->some View{
        VStack(alignment:.leading){HStack{Text(label);Spacer();Text(String(format:"%.2f",value.wrappedValue)).font(.caption.monospacedDigit())};Slider(value:value,in:range,onEditingChanged:{editing in if !editing{store.save()}})}
    }
}
struct LayoutControls: View {
    @EnvironmentObject var store:LibraryStore
    @Binding var layout: BookLayout
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("字号").font(.subheadline.weight(.medium))
                Spacer()
                Button {layout.size=max(14,layout.size-1)} label:{Image(systemName:"textformat.size.smaller")}
                Text("\(Int(layout.size))").font(.body.monospacedDigit()).frame(minWidth:30)
                Button {layout.size=min(38,layout.size+1)} label:{Image(systemName:"textformat.size.larger")}
            }
            Picker("字体",selection:Binding(get:{layout.font ?? store.prefs.font},set:{layout.font=$0})) {
                Text("系统字体").tag("")
                ForEach(store.fonts){f in Text(f.name).font(.custom(f.name,size:16)).tag(f.name)}
            }.font(.subheadline)
            control("字间距",$layout.letter,0...5)
            control("行间距",$layout.line,0...22)
            control("段落间距",$layout.paragraph,0...32)
            control("页边距",$layout.margin,12...65)
            Toggle("智能排版",isOn:$layout.smart).font(.subheadline)
            Toggle("段首缩进",isOn:$layout.indentation).font(.subheadline)
            Picker("翻页方式",selection:$layout.paging){Text("左右滑动").tag("左右滑动");Text("上下滚动").tag("上下滚动");Text("仿真翻页").tag("仿真翻页")}
                .font(.subheadline)
            Button("恢复默认排版"){layout=BookLayout(Preferences())}.font(.subheadline)
        }.buttonStyle(.bordered)
    }
    func control(_ name:String,_ value:Binding<Double>,_ range:ClosedRange<Double>)->some View {
        HStack(spacing:12) {
            Text(name).font(.caption).frame(width:66,alignment:.leading)
            Slider(value:value,in:range,step:1)
            Text("\(Int(value.wrappedValue))").font(.caption.monospacedDigit()).frame(width:25,alignment:.trailing)
        }
    }
}
struct VoiceControls: View {
    @EnvironmentObject var store:LibraryStore
    var voices:[AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().sorted { a,b in
            let az=a.language.hasPrefix("zh"),bz=b.language.hasPrefix("zh")
            return az != bz ? az : a.name < b.name
        }
    }
    var body:some View{
        VStack(alignment:.leading,spacing:14){
            Picker("系统朗读音色",selection:$store.prefs.voice){Text("系统普通话").tag("");ForEach(voices,id:\.identifier){v in Text("\(v.name) · \(v.language)").tag(v.identifier)}}
            Text("可在系统设置的辅助功能中下载更多声音。只有设备已有音色可离线朗读。").font(.caption).foregroundStyle(.secondary)
            Text("语速");Slider(value:$store.prefs.rate,in:0.15...0.65)
            Text("音调");Slider(value:$store.prefs.pitch,in:0.5...2)
            Text("音量");Slider(value:$store.prefs.volume,in:0...1)
        }.onDisappear{store.save()}
    }
}
struct SettingsView: View {
    @EnvironmentObject var store:LibraryStore
    private func metadata(_ key:String) -> String? {
        guard let text=Bundle.main.object(forInfoDictionaryKey:key) as? String,
              !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {return nil}
        return text
    }
    var body:some View {
        Form {
            Section("应用") {
               LabeledContent("书籍存储", value: "本机")
                LabeledContent("版本",value: Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "2.5")
            }
            Section("离线听书默认设置") { VoiceControls() }
            Section("关于奈芙") {
                Text("奈芙阅读器").font(.headline)
                if let author=metadata("NaifuAuthor"){LabeledContent("作者",value: author)}
                if let email=metadata("NaifuAuthorEmail"),let url=URL(string:"mailto:"+email){Link(email,destination:url)}
                if let repo=metadata("NaifuRepository"),let url=URL(string:repo),url.scheme=="https"{Link("GitHub 项目",destination:url)}
                Text("仅供个人学习与使用。未经作者授权，不得倒卖本应用的自有部分。").font(.footnote).foregroundStyle(.secondary)
                NavigationLink("开源许可") {
                    List {
                        Link("ZIPFoundation · MIT",destination:URL(string:"https://github.com/weichsel/ZIPFoundation")!)
                        Link("SwiftSoup · MIT",destination:URL(string:"https://github.com/scinfu/SwiftSoup")!)
                    }.navigationTitle("开源许可")
                }
            }
        }
        .scrollContentBackground(.hidden)
    }
}

