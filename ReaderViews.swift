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

// MARK: - Reading text and pagination
func formattedText(_ text:String,_ p:Preferences)->NSAttributedString{
    var s=text
    if p.smart {
        s=BookParser.replace(s,"(?m)^[ \\t\\u3000]+","")
        s=BookParser.replace(s,"\\n[ \\t]*\\n(?:[ \\t]*\\n)+","\n\n")
        s=BookParser.replace(s,"[ \\t]{2,}"," ")
    }
    let style=NSMutableParagraphStyle();style.lineSpacing=CGFloat(p.line);style.paragraphSpacing=CGFloat(p.paragraph);style.firstLineHeadIndent=p.indentation ? CGFloat(p.size*2) : 0
    style.alignment = .natural
    return NSAttributedString(string:s,attributes:[.font:p.uiFont,.foregroundColor:UIColor(p.ink),.paragraphStyle:style,.kern:CGFloat(p.letter)])
}
func paginate(_ text:NSAttributedString,_ size:CGSize)->[NSAttributedString]{
    guard text.length>0,size.width>30,size.height>60 else{return [text]}
    let storage=NSTextStorage(attributedString:text);let manager=NSLayoutManager();storage.addLayoutManager(manager)
    var pages:[NSAttributedString]=[];var end=0
    while end<text.length {
        let container=NSTextContainer(size:size);container.lineFragmentPadding=0;manager.addTextContainer(container)
        let glyphs=manager.glyphRange(for:container);let range=manager.characterRange(forGlyphRange:glyphs,actualGlyphRange:nil)
        if range.length==0 || NSMaxRange(range)<=end {break}
        pages.append(text.attributedSubstring(from:range));end=NSMaxRange(range)
    }
    if end<text.length {pages.append(text.attributedSubstring(from:NSRange(location:end,length:text.length-end)))}
    return pages.isEmpty ? [text] : pages
}
final class SelectableTextView:UITextView {
    var onSelection:((String)->Void)?
}
struct ReaderText:UIViewRepresentable{
    let text:NSAttributedString
    let scroll:Bool
    let onSelection:(String)->Void
    func makeCoordinator()->Coordinator{Coordinator()}
    func makeUIView(context:Context)->SelectableTextView{
        let tv=SelectableTextView();tv.isEditable=false;tv.isSelectable=true;tv.backgroundColor = .clear;tv.textContainerInset = .zero;tv.textContainer.lineFragmentPadding=0;tv.isScrollEnabled=scroll;tv.delegate=context.coordinator;tv.onSelection=onSelection;return tv
    }
    func updateUIView(_ uiView:SelectableTextView,context:Context){uiView.onSelection=onSelection;uiView.isScrollEnabled=scroll;if uiView.attributedText != text {let same=uiView.attributedText?.string == text.string;let offset=uiView.contentOffset;uiView.attributedText=text;uiView.setContentOffset(same ? offset : .zero,animated:false)}}
    final class Coordinator:NSObject,UITextViewDelegate{
        func textViewDidChangeSelection(_ textView:UITextView){
            guard let tv=textView as? SelectableTextView,tv.selectedRange.length>0,NSMaxRange(tv.selectedRange)<=tv.attributedText.length else{return}
            tv.onSelection?(tv.attributedText.attributedSubstring(from:tv.selectedRange).string)
        }
    }
}
struct CurlPages:UIViewControllerRepresentable{
    let pages:[NSAttributedString]
    @Binding var page:Int
    let onSelection:(String)->Void
    func makeCoordinator()->Coordinator{Coordinator(self)}
    func makeUIViewController(context:Context)->UIPageViewController{
        let vc=UIPageViewController(transitionStyle:.pageCurl,navigationOrientation:.horizontal,options:nil)
        vc.dataSource=context.coordinator;vc.delegate=context.coordinator;vc.isDoubleSided=false
        vc.view.backgroundColor = .clear
        if let initial=context.coordinator.controller(page){vc.setViewControllers([initial],direction:.forward,animated:false)}
        return vc
    }
    func updateUIViewController(_ vc:UIPageViewController,context:Context){
        let old=context.coordinator.parent.pages;context.coordinator.parent=self
        let current=vc.viewControllers?.first as? PageHost
        if current?.index != page || current == nil {
            if let target=context.coordinator.controller(page){vc.setViewControllers([target],direction:.forward,animated:false)}
        } else if old != pages,let current,pages.indices.contains(page) {
            current.rootView=ReaderText(text:pages[page],scroll:false,onSelection:onSelection)
        }
    }
    final class PageHost:UIHostingController<ReaderText>{let index:Int;init(index:Int,root:ReaderText){self.index=index;super.init(rootView:root);view.backgroundColor = .clear};@MainActor required dynamic init?(coder:NSCoder){fatalError("init(coder:)")}}
    @MainActor final class Coordinator:NSObject,UIPageViewControllerDataSource,UIPageViewControllerDelegate{
        var parent:CurlPages
        init(_ parent:CurlPages){self.parent=parent}
        func controller(_ index:Int)->PageHost?{guard parent.pages.indices.contains(index) else{return nil};return PageHost(index:index,root:ReaderText(text:parent.pages[index],scroll:false,onSelection:parent.onSelection))}
        func pageViewController(_ pageViewController:UIPageViewController,viewControllerBefore viewController:UIViewController)->UIViewController?{guard let host=viewController as? PageHost else{return nil};return controller(host.index-1)}
        func pageViewController(_ pageViewController:UIPageViewController,viewControllerAfter viewController:UIViewController)->UIViewController?{guard let host=viewController as? PageHost else{return nil};return controller(host.index+1)}
        func pageViewController(_ pageViewController:UIPageViewController,didFinishAnimating finished:Bool,previousViewControllers:[UIViewController],transitionCompleted completed:Bool){if completed,let host=pageViewController.viewControllers?.first as? PageHost{parent.page=host.index}}
    }
}
struct PDFPageView:UIViewRepresentable{
    let url:URL
    let index:Int
    func makeUIView(context:Context)->PDFView{let v=PDFView();v.autoScales=true;v.displayMode = .singlePage;v.displayDirection = .vertical;v.backgroundColor = .clear;v.document=PDFDocument(url:url);return v}
    func updateUIView(_ v:PDFView,context:Context){if let page=v.document?.page(at:index),v.currentPage != page{v.go(to:page)}}
}
struct DictionaryView:UIViewControllerRepresentable{
    let word:String
    func makeUIViewController(context:Context)->UIReferenceLibraryViewController{UIReferenceLibraryViewController(term:word)}
    func updateUIViewController(_ viewController:UIReferenceLibraryViewController,context:Context){}
}
func pinyin(_ word:String)->String{word.applyingTransform(.mandarinToLatin,reverse:false) ?? word}

// MARK: - System speech
final class SpeechPlayer:NSObject,ObservableObject,AVSpeechSynthesizerDelegate{
    private let synth=AVSpeechSynthesizer()
    @Published var playing=false
    @Published var range:NSRange?
    private var token:AVSpeechUtterance?
    private var speechTick:Date?
    var onTime:((Double)->Void)?
    var finished:(()->Void)?
    override init(){super.init();synth.delegate=self}
    func play(_ text:String,prefs:Preferences){
        stop()
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{return}
        do{try AVAudioSession.sharedInstance().setCategory(.playback,mode:.spokenAudio);try AVAudioSession.sharedInstance().setActive(true)}catch{}
        let u=AVSpeechUtterance(string:text);u.voice=AVSpeechSynthesisVoice(identifier:prefs.voice) ?? AVSpeechSynthesisVoice(language:"zh-CN")
        u.rate=Float(prefs.rate);u.pitchMultiplier=Float(prefs.pitch);u.volume=Float(prefs.volume)
        token=u;playing=true;synth.speak(u)
    }
    func flushTime(_ now:Date=Date()){if let start=speechTick{let amount=now.timeIntervalSince(start);if amount>0{onTime?(min(amount,3600))};speechTick=now}}
    func stop(){flushTime();speechTick=nil;token=nil;synth.stopSpeaking(at:.immediate);playing=false;range=nil}
    func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,didStart utterance:AVSpeechUtterance){DispatchQueue.main.async{if self.token===utterance{self.speechTick=Date()}}}
    func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,willSpeakRangeOfSpeechString characterRange:NSRange,utterance:AVSpeechUtterance){DispatchQueue.main.async{if self.token === utterance{self.range=characterRange}}}
    func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,didFinish utterance:AVSpeechUtterance){DispatchQueue.main.async{guard self.token === utterance else{return};self.flushTime();self.speechTick=nil;self.token=nil;self.playing=false;self.range=nil;self.finished?()}}
    func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,didCancel utterance:AVSpeechUtterance){DispatchQueue.main.async{if self.token === utterance{self.flushTime();self.speechTick=nil;self.playing=false;self.range=nil;self.token=nil}}}
}

// MARK: - Reading workspace
struct ReaderScreen: View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var phase
    let book:Book
    @State private var chapters:[Chapter]=[]
    @State private var index=0
    @State private var page=0
    @State private var pages:[NSAttributedString]=[]
    @State private var dimensions=CGSize.zero
    @State private var toolbar=true
    @State private var layoutOpen=false
    @State private var layout=BookLayout(Preferences())
    private var readerPrefs: Preferences {layout.applying(to:store.prefs)}
    @State private var sheet:ReaderSheet?
    @State private var selection=""
    @State private var search=""
    @State private var deadline:Date?
    @State private var lastTick=Date()
    @State private var lastReadSave=Date()
    @State private var ready=false
    @State private var pdfReflow=false
    @State private var pendingPage:Int?
    @StateObject private var speech=SpeechPlayer()
    private let ticker=Timer.publish(every:1,on:.main,in:.common).autoconnect()
    enum ReaderSheet:String,Identifiable{case toc,voice,dictionary,lookup;var id:String{rawValue}}
    var current:Chapter?{chapters.indices.contains(index) ? chapters[index] : nil}
    var isText:Bool{(current?.pdfPage == nil || pdfReflow) && current?.image == nil}
    var pageText:NSAttributedString{pages.indices.contains(page) ? pages[page] : NSAttributedString(string:"")}
    var body:some View{
        ZStack{
            Backdrop(reading:true)
            VStack(spacing:0){
                if toolbar{topBar}
                if layoutOpen {
                    ViewThatFits(in:.horizontal) {
                        HStack(spacing:14) {
                            readingContent.frame(minWidth:430)
                            layoutPanel.frame(width:340)
                        }
                        VStack(spacing:8) {
                            readingContent
                            layoutPanel.frame(maxHeight:300)
                        }
                    }.padding(.horizontal,10)
                } else {
                    readingContent
                }
                if toolbar{bottomBar}
                else if !isText{Button("显示工具栏"){toolbar=true}.padding(8)}
            }
        }
        .foregroundStyle(store.prefs.ink)
        .onAppear{
            layout=store.book(book.id)?.layout ?? BookLayout(store.prefs)
            chapters=store.chapters(book);index=min(max(0,book.position),max(0,chapters.count-1));pendingPage=book.pageOffset;ready=true;repaginate()
            store.update(book.id){$0.lastOpened=Date()}
            lastTick=Date();lastReadSave=Date()
            speech.onTime={seconds in store.addTime(book.id,seconds,listening:true)}
            speech.finished={if deadline.map({Date()>=$0}) ?? false{return};if layout.paging=="上下滚动" {if index+1<chapters.count{move(to:index+1,auto:true)}}else if page+1<pages.count || index+1<chapters.count{next(auto:true)}}
        }
        .onDisappear{speech.stop();speech.finished=nil;speech.onTime=nil;savePosition();saveLayout();store.save()}
        .onChange(of:phase){_ in speech.flushTime();lastTick=Date();savePosition();saveLayout();store.save()}
        .onChange(of:page){_ in savePosition()}
        .onChange(of:layout){_ in repaginate(keepPage:true)}
        .onChange(of:store.prefs.font){_ in repaginate(keepPage:true)}
        .onChange(of:pdfReflow){_ in speech.stop();repaginate()}
        .onChange(of:store.prefs.theme){_ in repaginate(keepPage:true)}
        .onChange(of:store.prefs.textHex){_ in repaginate(keepPage:true)}
        .onReceive(ticker){now in
            let elapsed=now.timeIntervalSince(lastTick);lastTick=now
            if let deadline,now>=deadline{speech.stop();self.deadline=nil}
            if elapsed>0 && elapsed<5 && ready && current != nil {
                if speech.playing{speech.flushTime(now)}
                else if phase == .active && sheet == nil && !layoutOpen{store.addTime(book.id,elapsed,listening:false)}
            }
        }
        .alert("阅读提示",isPresented:Binding(get:{store.error != nil},set:{if !$0{store.error=nil}})){Button("好"){store.error=nil}}message:{Text(store.error ?? "")}
        .sheet(item:$sheet){item in
            NavigationStack {
                Group {
                    switch item {
                    case .toc: tocView
                    case .voice: ScrollView{VStack(alignment:.leading,spacing:20){VoiceControls();Text("睡眠定时").font(.headline);HStack{ForEach([15,30,60],id:\.self){n in Button("\(n)分钟"){deadline=Date().addingTimeInterval(Double(n*60))}.buttonStyle(.bordered)}};Button("取消定时"){deadline=nil};if let d=deadline{Text("将在 "+d.formatted(date:.omitted,time:.shortened)+" 停止")};Button(speech.playing ? "停止朗读":"开始朗读"){sheet=nil;if speech.playing{speech.stop()}else{startSpeech()}}.buttonStyle(.borderedProminent)}.padding(24)}
                    case .dictionary: DictionaryView(word:selection)
                    case .lookup: lookupView
                    }
                }.navigationTitle(sheetTitle(item)).navigationBarTitleDisplayMode(.inline).toolbar{ToolbarItem(placement:.confirmationAction){Button("完成"){sheet=nil}}}
            }.presentationDetents(item == .toc ? [.large]:[.medium,.large])
        }
    }
    private func saveLayout() {
        guard ready,store.book(book.id)?.layout != layout else{return}
        store.update(book.id){$0.layout=layout}
    }
    private var layoutPanel: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("阅读排版").font(.headline)
                Spacer()
                Button { withAnimation(.easeInOut(duration:0.2)){layoutOpen=false};saveLayout() } label:{Image(systemName:"xmark.circle.fill").font(.title3)}
                    .accessibilityLabel("完成排版")
            }
            ScrollView {
                LayoutControls(layout:$layout)
                if current?.pdfPage != nil {Toggle("PDF 文字重排",isOn:$pdfReflow).disabled(current?.text.isEmpty != false && !pdfReflow)}
                HStack{Image(systemName:"sun.min");Slider(value:Binding(get:{Double(UIScreen.main.brightness)},set:{UIScreen.main.brightness=CGFloat($0)}),in:0.05...1);Image(systemName:"sun.max")}
            }
        }.padding(16).foregroundStyle(.primary).readerGlass()
    }
    private var readingContent: some View {
        GeometryReader{g in
                    let margin=CGFloat(layout.margin)
                    let textWidth=min(g.size.width,920)
                    let size=CGSize(width:max(50,textWidth-margin*2),height:max(70,g.size.height-22))
                    Group{
                        if let c=current{
                            if let pdf=c.pdfPage,!pdfReflow{PDFPageView(url:store.folder(book.id).appendingPathComponent(book.original),index:pdf)}
                            else if let image=c.image,let ui=UIImage(contentsOfFile:store.folder(book.id).appendingPathComponent(image).path){
                                ScrollView([.vertical,.horizontal]){Image(uiImage:ui).resizable().scaledToFit().frame(width:g.size.width)}
                            }else{
                                VStack(spacing:4){
                                    if layout.paging=="仿真翻页" && !pages.isEmpty {
                                        CurlPages(pages:displayPages(),page:$page,onSelection:selectWord)
                                    }else{
                                        ReaderText(text:displayPage(),scroll:layout.paging=="上下滚动",onSelection:selectWord)
                                            .id("\(index)-\(page)-\(layout.paging)")
                                            .gesture(DragGesture(minimumDistance:50).onEnded{v in
                                                if layout.paging=="左右滑动" && abs(v.translation.width)>abs(v.translation.height){if v.translation.width<0{next()}else{previous()}}
                                            },including:layout.paging=="左右滑动" ? .all : .none)
                                    }
                                    if !toolbar{Button{withAnimation{toolbar=true}}label:{Image(systemName:"ellipsis.circle").font(.title3)}.opacity(0.65)}
                                }.padding(.horizontal,margin).padding(.top,10).frame(maxWidth:920)
                            }
                        }else if ready{Text("未找到书籍内容，请重新导入。").foregroundStyle(.secondary)}
                        else{ProgressView("正在打开…")}
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                    .onAppear{dimensions=size;repaginate(keepPage:true)}
                    .onChange(of:size){newSize in dimensions=newSize;repaginate(keepPage:true)}
                }
    }
    var topBar:some View{
        HStack(spacing:16){
            Button{dismiss()}label:{Image(systemName:"chevron.left").font(.title3.weight(.semibold))}
            VStack(alignment:.leading,spacing:3){Text(book.title).font(.subheadline.bold()).lineLimit(1);Text(current?.title ?? "").font(.caption2).lineLimit(1).foregroundStyle(.secondary)}
            Spacer()
            Button{store.update(book.id){if $0.bookmarks.contains(index){$0.bookmarks.removeAll{$0==index}}else{$0.bookmarks.append(index)}}}label:{Image(systemName:store.book(book.id)?.bookmarks.contains(index)==true ? "bookmark.fill":"bookmark")}
            Button{withAnimation{toolbar=false;layoutOpen=false};saveLayout()}label:{Image(systemName:"arrow.down.right.and.arrow.up.left")}
        }.padding(12).readerGlass().padding(.horizontal,16).padding(.vertical,6)
    }
    var bottomBar:some View{
        VStack(spacing:9){
            HStack{
                Button{previous()}label:{Image(systemName:"chevron.left.circle.fill").font(.title2)}.disabled(index==0 && page==0)
                Spacer()
                Text("\(index+1)/\(max(1,chapters.count))  ·  \(page+1)/\(max(1,pages.count))").font(.caption.monospacedDigit())
                Spacer()
                Button{next()}label:{Image(systemName:"chevron.right.circle.fill").font(.title2)}.disabled(index>=chapters.count-1 && page>=pages.count-1)
            }
            Slider(value:Binding(get:{Double(index)},set:{move(to:Int($0.rounded()))}),in:0...Double(max(1,chapters.count-1)),step:1).disabled(chapters.count<2)
            HStack{
                tool("目录","list.bullet"){sheet = .toc}
                tool(speech.playing ? "停止":"听书",speech.playing ? "stop.circle":"headphones"){if speech.playing{speech.stop()}else{startSpeech()}}
                tool("声音","slider.horizontal.3"){sheet = .voice}
                tool("查字","character.book.closed"){sheet = .lookup}
                tool("排版","textformat.size"){withAnimation(.easeInOut(duration:0.2)){layoutOpen.toggle()};if !layoutOpen{saveLayout()}}
            }
        }.padding(12).readerGlass().padding(.horizontal,16).padding(.bottom,8)
    }
    func tool(_ title:String,_ icon:String,_ action:@escaping()->Void)->some View{
        Button(action:action){VStack(spacing:5){Image(systemName:icon).font(.title3);Text(title).font(.caption2)}.frame(maxWidth:.infinity)}.buttonStyle(.plain)
    }
    var tocView:some View{
        List{
            if let b=store.book(book.id),!b.bookmarks.isEmpty{
                Section("书签"){ForEach(b.bookmarks.filter{chapters.indices.contains($0)},id:\.self){i in Button(chapters[i].title){move(to:i);sheet=nil}}}
            }
            Section("章节目录"){
                ForEach(chapters.indices.filter{search.isEmpty || chapters[$0].title.localizedCaseInsensitiveContains(search)},id:\.self){i in
                    Button{move(to:i);sheet=nil}label:{HStack{Text(chapters[i].title);Spacer();if index==i{Image(systemName:"checkmark.circle.fill")}}}
                }
            }
        }.searchable(text:$search,prompt:"搜索章节")
    }
    var lookupView:some View{
        Form{
            Section("汉字 / 词语"){TextField("输入或长按正文选择文字",text:$selection);if !selection.isEmpty{Text(pinyin(selection)).font(.title2);Button("查询系统词典"){sheet=nil;let term=selection;DispatchQueue.main.asyncAfter(deadline:.now()+0.35){selection=term;sheet = .dictionary}};Button("朗读读音"){speech.play(selection,prefs:store.prefs)}}}
            Section("联网百科"){
                if !selection.isEmpty{
                    if let encoded=selection.addingPercentEncoding(withAllowedCharacters:.urlPathAllowed),let url=URL(string:"https://baike.baidu.com/item/"+encoded){Link("百度百科",destination:url)}
                    if let encoded=selection.addingPercentEncoding(withAllowedCharacters:.urlPathAllowed),let url=URL(string:"https://zh.wikipedia.org/wiki/"+encoded){Link("维基百科",destination:url)}
                }
                Text("百科需联网，词典使用已下载的系统词库。").font(.caption)
            }
        }
    }
    func sheetTitle(_ item:ReaderSheet)->String{switch item{case .toc:return "目录与书签";case .voice:return "听书设置";case .dictionary:return selection;case .lookup:return "查词与拼音"}}
    func selectWord(_ word:String){if word.count<=80{selection=word}}
    func displayPage()->NSAttributedString{highlight(pageText)}
    func displayPages()->[NSAttributedString]{pages.enumerated().map{$0.offset==page ? highlight($0.element):$0.element}}
    func highlight(_ value:NSAttributedString)->NSAttributedString{
        guard speech.playing,let r=speech.range,NSMaxRange(r)<=value.length else{return value}
        let s=NSMutableAttributedString(attributedString:value);s.addAttribute(.backgroundColor,value:UIColor(store.prefs.palette.1.opacity(0.28)),range:r);return s
    }
    func repaginate(keepPage:Bool=false){
        let oldOffset = pages.prefix(max(0,min(page,pages.count))).reduce(0){$0+$1.length}
        guard let c=current else{pages=[];page=0;return}
        let a=formattedText(c.text,readerPrefs)
        pages=layout.paging=="上下滚动" || !isText ? [a] : paginate(a,dimensions)
        if let pending=pendingPage,dimensions.width>30,dimensions.height>60{page=min(pending,max(0,pages.count-1));pendingPage=nil}else if keepPage {
            var offset=oldOffset
            var target=0
            for (i,p) in pages.enumerated() {
                target=i
                if offset < p.length {break}
                offset -= p.length
            }
            page=target
        } else {page=0}
    }
    func savePosition(){guard ready,pendingPage==nil else{return};if let old=store.book(book.id),old.position != index || old.pageOffset != page{store.update(book.id){$0.position=index;$0.pageOffset=page}}}
    func move(to i:Int,auto:Bool=false){guard chapters.indices.contains(i) else{return};let should=auto || speech.playing;speech.stop();index=i;repaginate();savePosition();if should{startSpeech()}}
    func next(auto:Bool=false){
        let should=auto || speech.playing
        if page+1<pages.count{speech.stop();page+=1;if should{startSpeech()}}
        else if index+1<chapters.count{move(to:index+1,auto:should)}
        else{speech.stop()}
    }
    func previous(){
        let should=speech.playing;speech.stop()
        if page>0{page-=1}
        else if index>0{index-=1;repaginate();page=max(0,pages.count-1);savePosition()}
        if should{startSpeech()}
    }
    func startSpeech(){let text=pageText.string;if text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty{store.error="当前页没有可朗读的文字。";return};speech.play(text,prefs:store.prefs)}
}

