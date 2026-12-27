import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct GuideTopic: Decodable, Identifiable {
    struct Article:Decodable,Identifiable {
        let heading:String, body:String
        var id:String {heading}
    }
    let id:String, title:String, intro:String, articles:[Article]
    static let purpose=["create":"合并资料或逐项打包","extract":"把整包内容取到原目录",
                        "browse":"先预览，再挑选需要的文件","test":"检查损坏、密码和缺卷"]
    var symbol:String {
        switch id {
        case "start":return "sparkles"
        case "finder":return "cursorarrow.click.2"
        case "zip":return "folder.badge.gearshape"
        case "password":return "lock"
        case "create":return "archivebox"
        case "extract":return "folder.badge.plus"
        case "browse":return "list.bullet.rectangle"
        case "test":return "checkmark.shield"
        case "move":return "desktopcomputer"
        case "maintain":return "wrench.and.screwdriver"
        case "faq":return "questionmark.bubble"
        default:return "info.circle"
        }
    }
    var plainText:String {
        ([title,intro]+articles.map{$0.heading+"\n"+$0.body}).joined(separator:"\n\n")
    }
    func filtered(by query:String)->[Article] {
        let aliases=["move":"换机 换电脑 迁移 新电脑 重装 安装包","maintain":"删除软件 升级 更新 维护 卸载","finder":"Finder 右键 菜单","zip":"压缩 设置 ZIP Windows","create":"打包 合并 单独压缩 批量压缩","extract":"解压缩 批量解压 整包","browse":"预览 搜索 只解压 选择提取 编辑","test":"校验 损坏 检测 完整性 缺卷","password":"密码 分卷 加密"]
        if aliases[id]?.localizedCaseInsensitiveContains(query)==true || title.localizedCaseInsensitiveContains(query) || intro.localizedCaseInsensitiveContains(query) {return articles}
        return articles.filter { $0.heading.localizedCaseInsensitiveContains(query) || $0.body.localizedCaseInsensitiveContains(query) }
    }
}

final class GuideBook:ObservableObject {
    @Published var workflows:[FinderActions.Workflow]=[]
    @Published var matched=Set<String>()
    @Published var issue=""
    func refresh() {
        do {
            workflows=try FinderActions.workflows()
            matched=Set(workflows.filter{$0.matches}.map{$0.id})
            issue=""
        }catch{issue=error.localizedDescription;workflows=[];matched=[]}
    }
    let topics:[GuideTopic]
    let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
    @Published var current:String="start"
    @Published var search=""
    var query:String {search.trimmingCharacters(in:.whitespacesAndNewlines)}
    init()throws {
        guard let url=Bundle.main.url(forResource:"Guide",withExtension:"json") else {throw CocoaError(.fileNoSuchFile)}
        topics=try JSONDecoder().decode([GuideTopic].self,from:Data(contentsOf:url))
        guard !topics.isEmpty else {throw CocoaError(.fileReadCorruptFile)}
    }
    func show(_ topic:String) {
        search=""
        current=topic
    }
    var text:String {
        (["轻压 "+version+" 使用指南"]+topics.map{$0.plainText} +
            ["Apple 首次打开说明\n"+Self.apple,"7-Zip 发行与源码\n"+Self.upstream]).joined(separator:"\n\n────────────\n\n")+"\n"
    }
    static let apple="https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac"
    static let upstream="https://github.com/ip7z/7zip/releases/tag/26.06"
    func save() {
        let panel=NSSavePanel()
        panel.allowedContentTypes=[.plainText]
        panel.nameFieldStringValue="轻压 "+version+" 使用指南.txt"
        panel.title="导出离线使用指南"
        panel.prompt="导出"
        if panel.runModal() == .OK,let dest=panel.url {
            do {try text.write(to:dest,atomically:true,encoding:.utf8)}
            catch {message("未能导出使用指南",error.localizedDescription)}
        }
    }
}

final class HelpCenter {
    static let shared=HelpCenter()
    private var window:NSWindow?
    private var guide:GuideBook?
    func show(model:Model,topic:String?=nil) {
        if let window=window,let book=guide {
            if let topic=topic {book.show(topic)}
            if window.isMiniaturized {window.deminiaturize(nil)}
            window.makeKeyAndOrderFront(nil)
            return
        }
        do {
            let book=try GuideBook()
            if let topic=topic {book.show(topic)}
            let host=NSHostingController(rootView:GuideReader(book:book,model:model))
            let w=NSWindow(contentViewController:host)
            w.title="轻压使用指南"
            w.styleMask=[.titled,.closable,.miniaturizable,.resizable]
            w.setContentSize(NSSize(width:908,height:650))
            w.contentMinSize=NSSize(width:765,height:540)
            w.setFrameAutosaveName("QingGuideWindow")
            w.isReleasedWhenClosed=false
            if !w.setFrameUsingName("QingGuideWindow") {w.center()}
            self.guide=book;self.window=w
            w.makeKeyAndOrderFront(nil)
        } catch {message("无法读取内置使用指南","请用完整的安装包重新安装轻压。\n"+error.localizedDescription)}
    }
    func close() {window?.orderOut(nil)}
}

private struct GuideReader:View {
    @ObservedObject var book:GuideBook
    @ObservedObject var model:Model
    @FocusState private var finding:Bool
    private var accent:Color {Color(nsColor:NSColor(name:nil){a in
        a.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ?
        NSColor(srgbRed:0.24,green:0.81,blue:0.73,alpha:1) : NSColor(srgbRed:0.0,green:0.42,blue:0.40,alpha:1)
    })}
    func choose(_ id:String) {
        finding=false
        book.show(id)
    }
    var sidebar:some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:10) {
                Image(systemName:"book.closed.fill").font(.title2).foregroundStyle(.white)
                    .frame(width:35,height:35).background(teal.gradient,in:RoundedRectangle(cornerRadius:10))
                VStack(alignment:.leading,spacing:3) {
                    Text("轻压帮助").font(.system(size:16,weight:.semibold))
                    Text("离线指南  ·  "+book.version).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.leading,7).padding(.top,20)
            HStack(spacing:6){
                Button {finding=true} label:{Image(systemName:"magnifyingglass")}
                    .keyboardShortcut("f",modifiers:.command).buttonStyle(.plain).help("搜索帮助（⌘F）")
                TextField("搜索帮助",text:$book.search)
                    .textFieldStyle(.plain).focused($finding).onSubmit{}
                if book.search.isEmpty {
                    Text("⌘F").font(.caption).foregroundStyle(.tertiary)
                }else{
                    Button{book.search="";finding=true}label:{Image(systemName:"xmark.circle.fill")}
                        .buttonStyle(.plain).accessibilityLabel("清除搜索")
                }
            }.padding(.horizontal,9).frame(height:31)
                .background(.background,in:RoundedRectangle(cornerRadius:8))
                .overlay(RoundedRectangle(cornerRadius:8).stroke(finding ? accent:.primary.opacity(0.09),lineWidth:finding ? 1.5:1))
                .padding(.top,19)
            ScrollView {
                VStack(alignment:.leading,spacing:2) {
                    ForEach(book.topics) { topic in
                        if let group=["create":"主页四大功能","finder":"更多用法","move":"安装与维护"][topic.id] {
                            Text(group)
                                .font(.system(size:11,weight:.semibold)).foregroundStyle(.secondary)
                                .padding(.leading,9).padding(.top,7).padding(.bottom,2)
                        }
                        let current=book.current==topic.id && book.query.isEmpty
                        Button {choose(topic.id)} label:{
                            HStack(spacing:9) {
                                Image(systemName:topic.symbol).frame(width:18).foregroundStyle(current ? Color.white:accent)
                                Text(topic.title).fontWeight(current ? .semibold:.regular).lineLimit(1)
                                Spacer(minLength:0)
                            }.padding(.horizontal,9).frame(height:29)
                                .background(current ? teal:Color.clear,in:RoundedRectangle(cornerRadius:8))
                                .foregroundStyle(current ? Color.white:.primary).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(current ? [.isSelected]:[])
                    }
                }.padding(.vertical,7)
            }
            Divider()
            Button{book.save()}label:{Label("导出使用指南…",systemImage:"square.and.arrow.up")}
                .buttonStyle(.borderless).padding(.vertical,16).padding(.leading,8)
        }.padding(.horizontal,14).frame(width:220).background(Color(nsColor:.windowBackgroundColor))
    }
    func article(_ a:GuideTopic.Article) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Text(a.heading).font(.system(size:15,weight:.semibold)).accessibilityAddTraits(.isHeader)
            Text(a.body).font(.system(size:14)).lineSpacing(5).fixedSize(horizontal:false,vertical:true)
                .foregroundStyle(.primary.opacity(0.86))
        }.textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
    }
    var locateApp:some View {
        Button{NSWorkspace.shared.activateFileViewerSelecting([FinderActions.app])}label:{
            Label("在访达中显示轻压",systemImage:"folder")
        }
    }
    var repair:some View {
        Button{FinderActions.setup(true);book.refresh()}label:{Label("安装或修复访达右键菜单",systemImage:"wrench")}
            .disabled(model.busy)
    }
    var status:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Label("本机安装状态",systemImage:"desktopcomputer").font(.headline)
                Spacer()
                Button("刷新"){book.refresh()}.buttonStyle(.borderless)
            }
            Text(FinderActions.app.path).textSelection(.enabled).font(.callout).foregroundStyle(.secondary)
            Divider()
            if book.issue.isEmpty {
                ForEach(book.workflows,id:\.id) {wf in
                    let valid=book.matched.contains(wf.id)
                    HStack(spacing:8) {
                        Image(systemName:valid ? "checkmark.circle.fill":"exclamationmark.circle")
                            .foregroundStyle(valid ? accent:Color.orange)
                        Text(wf.url.deletingPathExtension().lastPathComponent)
                        Spacer()
                        Text(valid ? "已安装":"待检查").foregroundStyle(.secondary)
                    }.font(.callout)
                }
                Text("此处核对工作流程文件。菜单是否可见，请在访达「快速操作 → 自定义…」中查看。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }else{Text(book.issue)}
            ViewThatFits(in:.horizontal) {
                HStack {repair;locateWorkflows}
                VStack(alignment:.leading) {repair;locateWorkflows}
            }
        }.padding(16).background(accent.opacity(0.055),in:RoundedRectangle(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).stroke(accent.opacity(0.17)))
            .onAppear{book.refresh()}
    }
    var locateWorkflows:some View {
        Button("定位工作流程") {
            let urls=book.workflows.filter{$0.matches}.map{$0.url}
            if urls.isEmpty {NSWorkspace.shared.open(FinderActions.root)}
            else {NSWorkspace.shared.activateFileViewerSelecting(urls)}
        }
    }
    @ViewBuilder func shortcuts(_ id:String)->some View {
        if id=="start" {
            LazyVGrid(columns:[GridItem(.flexible(),spacing:12), GridItem(.flexible())],spacing:10) {
                ForEach(book.topics.filter { GuideTopic.purpose[$0.id] != nil }) { topic in
                    Button { choose(topic.id) } label: {
                        VStack(alignment:.leading,spacing:8) {
                            HStack(spacing:8) {
                                Image(systemName:topic.symbol).foregroundStyle(accent).font(.title3).frame(width:21)
                                Text(topic.title).font(.system(size:15,weight:.semibold))
                                Spacer()
                                Image(systemName:"chevron.right").foregroundStyle(.secondary).font(.caption)
                            }
                            Text(GuideTopic.purpose[topic.id] ?? "").foregroundStyle(.secondary)
                                .font(.callout).fixedSize(horizontal:false,vertical:true)
                        }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                            .background(accent.opacity(0.055),in:RoundedRectangle(cornerRadius:12))
                            .overlay(RoundedRectangle(cornerRadius:12).stroke(accent.opacity(0.14)))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).help("查看「"+topic.title+"」分步教程")
                }
            }
        }else if id=="move" {
            HStack(spacing:12) {
                locateApp
                Link("Apple 首次打开说明 ↗",destination:URL(string:GuideBook.apple)!)
            }
        }else if id=="maintain" {
            status
        }else if id=="finder" {
            Button("检查右键菜单安装状态 →"){choose("maintain")}.buttonStyle(.borderless)
        }else if id=="about" {
            HStack(spacing:12){
                locateApp
                Button("查看 7-Zip 许可") {
                    if let f=Bundle.main.url(forResource:"7-Zip-License",withExtension:"txt") {NSWorkspace.shared.open(f)}
                }
                Link("官方源码 ↗",destination:URL(string:GuideBook.upstream)!)
            }
        }
    }
    func page(_ topic:GuideTopic)->some View {
        VStack(alignment:.leading,spacing:22){
            VStack(alignment:.leading,spacing:10) {
                if GuideTopic.purpose[topic.id] != nil {
                    Button{choose("start")}label:{Label("返回快速上手",systemImage:"chevron.left")}
                        .buttonStyle(.borderless).font(.callout.weight(.semibold))
                }else{
                    Label("轻压使用指南",systemImage:topic.symbol).foregroundStyle(accent).font(.callout.weight(.semibold))
                }
                Text(topic.title).font(.system(size:27,weight:.bold)).accessibilityAddTraits(.isHeader)
                Text(topic.intro).font(.system(size:14)).foregroundStyle(.secondary).lineSpacing(4)
                    .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
            }
            shortcuts(topic.id)
            Divider()
            ForEach(topic.articles){part in article(part)}
            Divider()
            HStack {
                if topic.id=="maintain" {locateApp}
                Spacer()
                if let next=book.topics.drop(while:{$0.id != topic.id}).dropFirst().first {
                    Button(next.title+"  →"){choose(next.id)}.buttonStyle(.borderless)
                }else{Button("返回快速上手"){choose("start")}.buttonStyle(.borderless)}
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var searchResults:some View {
        let q=book.query
        let count=book.topics.reduce(0){$0+$1.filtered(by:q).count}
        return VStack(alignment:.leading,spacing:20) {
            Text("搜索结果").font(.system(size:25,weight:.bold))
            if count==0 {
                Text("没有匹配的说明。试试「换机」「分卷」「密码」或「乱码」。").foregroundStyle(.secondary)
                Button("清除搜索"){book.search="";finding=true}
            }else{
                Text("找到 \(count) 条说明").foregroundStyle(.secondary)
                ForEach(book.topics){topic in
                    let matches=topic.filtered(by:q)
                    if !matches.isEmpty {
                        Divider()
                        Button{choose(topic.id)}label:{Label(topic.title+"  →",systemImage:topic.symbol)}
                            .font(.headline).buttonStyle(.borderless)
                        if topic.intro.localizedCaseInsensitiveContains(q) {
                            Text(topic.intro).font(.body).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        ForEach(matches){part in article(part)}
                    }
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var body:some View {
        HStack(spacing:0){
            sidebar
            Divider()
            ScrollView {
                Group {
                    if !book.query.isEmpty {searchResults}
                    else if let topic=book.topics.first(where:{$0.id==book.current}) {page(topic)}
                }.padding(.horizontal,32).padding(.vertical,29)
            }.id(book.current+"\n"+book.query)
                .background(Color(nsColor:.textBackgroundColor))
        }.tint(accent).frame(minWidth:765,minHeight:540)
    }
}
