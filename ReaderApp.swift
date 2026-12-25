import SwiftUI
import UniformTypeIdentifiers

@main
struct ReaderApp: App {
    var body: some Scene {
        WindowGroup {
            LibraryView()
        }
    }
}

struct LibraryView: View {
    @State private var books: [URL] = []
    @State private var importing = false
    @State private var errorMessage = ""
    @State private var showError = false

    private var folder: URL {
        FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        )[0]
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(books, id: \.self) { book in
                    NavigationLink {
                        ReadingView(book: book)
                    } label: {
                        Label(
                            book.deletingPathExtension().lastPathComponent,
                            systemImage: "book.closed"
                        )
                    }
                }
                .onDelete(perform: deleteBooks)
            }
            .overlay {
                if books.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "books.vertical")
                            .font(.system(size: 60))
                        Text("书架空空的")
                        Button("导入小说") {
                            importing = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("我的书架")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        importing = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .fileImporter(
                isPresented: $importing,
                allowedContentTypes: [.plainText],
                allowsMultipleSelection: true
            ) { result in
                do {
                    for url in try result.get() {
                        let access = url.startAccessingSecurityScopedResource()
                        defer {
                            if access {
                                url.stopAccessingSecurityScopedResource()
                            }
                        }

                        var destination = folder.appendingPathComponent(
                            url.lastPathComponent
                        )

                        if FileManager.default.fileExists(
                            atPath: destination.path
                        ) {
                            destination = folder.appendingPathComponent(
                                UUID().uuidString + "-" + url.lastPathComponent
                            )
                        }

                        try FileManager.default.copyItem(
                            at: url,
                            to: destination
                        )
                    }
                    loadBooks()
                } catch {
                    errorMessage = error.localizedDescription
                    showError = true
                }
            }
            .alert("操作失败", isPresented: $showError) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(errorMessage)
            }
            .onAppear(perform: loadBooks)
        }
    }

    private func loadBooks() {
        books = (
            (try? FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: nil
            )) ?? []
        )
        .filter { $0.pathExtension.lowercased() == "txt" }
        .sorted {
            $0.lastPathComponent < $1.lastPathComponent
        }
    }

    private func deleteBooks(at offsets: IndexSet) {
        for index in offsets {
            do {
                try FileManager.default.removeItem(at: books[index])
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
        }
        loadBooks()
    }
}

struct ReadingView: View {
    let book: URL

    @AppStorage("readerFontSize")
    private var fontSize = 20.0

    @AppStorage("readerTheme")
    private var theme = 0

    @State private var pages: [String] = []
    @State private var page = 0
    @State private var showSettings = false

    private var progressKey: String {
        "progress-" + book.lastPathComponent
    }

    private var background: Color {
        switch theme {
        case 1:
            return Color(red: 0.88, green: 0.93, blue: 0.84)
        case 2:
            return Color.black
        default:
            return Color(red: 0.98, green: 0.95, blue: 0.88)
        }
    }

    private var ink: Color {
        theme == 2 ? .white : .black
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    Color.clear.frame(height: 1).id("top")

                    Text(pages.indices.contains(page) ? pages[page] : "正在加载")
                        .font(.system(size: fontSize))
                        .foregroundStyle(ink)
                        .lineSpacing(10)
                        .frame(maxWidth: 760, alignment: .leading)
                        .padding(24)
                        .frame(maxWidth: .infinity)
                        .textSelection(.enabled)
                }
                .onChange(of: page) { _ in
                    proxy.scrollTo("top", anchor: .top)
                    UserDefaults.standard.set(page, forKey: progressKey)
                }
            }

            HStack {
                Button {
                    if page > 0 { page -= 1 }
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(page == 0)

                Spacer()

                Text("\(pages.isEmpty ? 0 : page + 1) / \(pages.count)")
                    .font(.footnote)

                Spacer()

                Button {
                    if page + 1 < pages.count { page += 1 }
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(page + 1 >= pages.count)
            }
            .foregroundStyle(ink)
            .padding(20)
        }
        .background(background)
        .navigationTitle(
            book.deletingPathExtension().lastPathComponent
        )
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button {
                showSettings = true
            } label: {
                Image(systemName: "textformat.size")
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                Form {
                    Section("字体大小") {
                        Slider(value: $fontSize, in: 14...36, step: 1)
                        Text("\(Int(fontSize))")
                    }

                    Section("阅读背景") {
                        Picker("主题", selection: $theme) {
                            Text("暖色纸张").tag(0)
                            Text("护眼绿色").tag(1)
                            Text("夜间模式").tag(2)
                        }
                        .pickerStyle(.inline)
                    }

                    Section("阅读进度") {
                        if pages.count > 1 {
                            Slider(
                                value: Binding(
                                    get: { Double(page) },
                                    set: { page = Int($0) }
                                ),
                                in: 0...Double(pages.count - 1),
                                step: 1
                            )
                        }
                    }
                }
                .navigationTitle("阅读设置")
                .toolbar {
                    Button("完成") {
                        showSettings = false
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .onAppear(perform: loadBook)
    }

    private func loadBook() {
        do {
            let data = try Data(contentsOf: book)
            let gb18030 = String.Encoding(rawValue: 0x80000632)

            guard let text =
                String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: gb18030)
                ?? String(data: data, encoding: .utf16)
            else {
                pages = ["无法识别此文件的文字编码。"]
                return
            }

            var result: [String] = []
            var start = text.startIndex

            while start < text.endIndex {
                let end = text.index(
                    start,
                    offsetBy: 1200,
                    limitedBy: text.endIndex
                ) ?? text.endIndex

                result.append(String(text[start..<end]))
                start = end
            }

            pages = result.isEmpty ? ["这本书没有内容。"] : result

            page = min(
                max(0, UserDefaults.standard.integer(forKey: progressKey)),
                pages.count - 1
            )
        } catch {
            pages = ["无法打开文件：" + error.localizedDescription]
        }
    }
}
