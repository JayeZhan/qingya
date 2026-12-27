import AppKit
import SwiftUI
import Quartz

let teal = Color(red:0.00, green:0.49, blue:0.48)
let fm = FileManager.default
typealias Job = [String:Any]
func leaf(_ path:String)->String { URL(fileURLWithPath:path).lastPathComponent }
func parent(_ path:String)->String { URL(fileURLWithPath:path).deletingLastPathComponent().path }
func bytes(_ n:Int64)->String { ByteCountFormatter.string(fromByteCount:n, countStyle:.file) }
struct Row: Identifiable, Decodable {
    let path:String, size:Int64, dir:Bool, link:Bool, encrypted:Bool, date:String, method:String
    var id:String { path }
}
struct Reply: Decodable {
    var status:String?, progress:Int?, entries:[Row]?, outputs:[String]?, details:[String]?
    var done:Bool?, cancelled:Bool?, needPassword:Bool?, error:String?, source:String?, encrypted:Bool?, legacy:Bool?
}
enum Screen {case home,create,browse,finish}

func message(_ title:String,_ content:String) {
    let a=NSAlert()
    a.messageText=title; a.informativeText=content
    a.addButton(withTitle:"知道了"); a.runModal()
}
func ask(_ title:String,_ detail:String,_ initial:String="",secret:Bool=false)->String? {
    let a=NSAlert()
    a.messageText=title; a.informativeText=detail
    a.addButton(withTitle:"确定"); a.addButton(withTitle:"取消")
    let field:NSTextField = secret ? NSSecureTextField() : NSTextField()
    field.frame=NSRect(x:0,y:0,width:320,height:26)
    field.placeholderString=secret ? "压缩包密码" : "输入名称"
    field.stringValue=initial
    a.accessoryView=field; a.window.initialFirstResponder=field
    return a.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
}
func openDialog(_ title:String,dirs:Bool,multi:Bool,onlyDirs:Bool=false,at:String="")->[String] {
    let box=NSOpenPanel()
    box.title=title; box.prompt="选择"
    box.canChooseDirectories=dirs;box.canChooseFiles = !onlyDirs;box.canCreateDirectories=onlyDirs
    box.allowsMultipleSelection=multi
    if !at.isEmpty {box.directoryURL=URL(fileURLWithPath:at)}
    return box.runModal() == .OK ? box.urls.map{$0.path} : []
}
func uniqueArchives(_ paths:[String])->[String] {
    var keys=Set<String>()
    return paths.filter { p in
        let key=p.replacingOccurrences(of:#"(?i)(\.(?:zip|7z))\.\d{3,}$"#,with:"$1.001",options:.regularExpression)
                 .replacingOccurrences(of:#"(?i)\.part\d+\.rar$"#,with:".part1.rar",options:.regularExpression)
                 .replacingOccurrences(of:#"(?i)\.z\d{2}$"#,with:".zip",options:.regularExpression)
                 .replacingOccurrences(of:#"(?i)\.r\d{2}$"#,with:".rar",options:.regularExpression)
        return keys.insert(key).inserted
    }
}

final class Model:NSObject,ObservableObject {
    @Published var screen:Screen = .home
    @Published var paths=[String](); @Published var dest=""; @Published var name=""; @Published var fmt="zip"; @Published var level=5; @Published var volume=""; @Published var encrypt=false; @Published var hide=true
    @Published var password=""; @Published var confirm=""; @Published var clean=true; @Published var verify=true; @Published var encoding=0
    @Published var rows=[Row](); @Published var selection=Set<String>(); @Published var query=""; @Published var locked=false
    @Published var busy=false; @Published var progress = -1; @Published var taskText=""; @Published var footer=""; @Published var summary=""; @Published var results=[String](); @Published var reports=[String]()
    @Published var over=false
    @Published var showPaths=false
    @Published var separate=false
    var process:Process?, pending=[Job](), failures=[String](), queueSize=0, quick=false, cancelling=false
    var previewPanel:NSPanel?, previewFile:URL?
    let previewDir=fm.temporaryDirectory.appendingPathComponent("QingArchive-"+UUID().uuidString)
    var readerSecret=""
    var legacy=false
    var editable:Bool { !locked && !legacy && ["zip","7z"].contains(URL(fileURLWithPath:paths.first ?? "").pathExtension.lowercased()) }
    var canEncrypt:Bool { ["zip","7z"].contains(fmt) }
    var selectedRows:[Row] { rows.filter{selection.contains($0.path)} }
    var zipSource:Bool { paths.first?.lowercased().contains(".zip") ?? false }
    func reset(){
        closePreview()
        separate=false;legacy=false
        paths=[];dest="";name="";fmt="zip";level=5;volume="";encrypt=false;hide=true
        password="";confirm="";readerSecret="";clean=true;verify=true;encoding=0
        rows=[];selection=[];query="";locked=false;footer="";summary="";results=[];reports=[]
        pending=[];failures=[];queueSize=0;quick=false;screen = .home;showPaths=false;over=false
    }
    func start(_ method:String,_ list:[String]){
        guard !busy && !list.isEmpty else{return}
        reset()
        paths=list;dest=parent(list[0])
        switch method {
        case "create":
            name=list.count==1 ? leaf(list[0]) : "归档"
            screen = .create
        case "list":
            paths=[list[0]]
            reload()
        default:
            quick=method=="extract" || method=="windows"
            let archives=method=="windows" ? list:uniqueArchives(list)
            pending=archives.map{["mode":method,"paths":[$0]]}
            queueSize=pending.count;next()
        }
    }
    func choose(_ action:String) {
        if action=="windows" {start(action,openDialog("选择要分别压缩的文件夹",dirs:true,multi:true,onlyDirs:true));return}
        let input=openDialog(action=="create" ? "选择文件和文件夹" : "选择压缩包",dirs:action=="create",multi:action != "list")
        start(action,input)
    }
    func saveTo() {
        if let d=openDialog("选择目标文件夹",dirs:true,multi:false,onlyDirs:true,at:dest).first {dest=d}
    }
    func create(){
        let actual=canEncrypt && encrypt
        if !separate && (name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || name.contains("/")) {
            return message("请修改压缩包名称","请输入名称，且不要包含斜杠。")
        }
        var split=0
        if canEncrypt && !volume.isEmpty {
            guard let n=Int(volume), n>0, n<=1048576 else {return message("请检查分卷大小","请填入正整数，单位为 MB。留空表示不分卷。")}
            split=n
        }
        if actual && (password.isEmpty || password != confirm) {return message("请检查密码","请输入密码，并确保两次输入一致。")}
        let j:Job=["mode":"create","paths":paths,"dest":dest,"name":name,"format":fmt,"volume":split,
                   "level":level,"clean":clean,"password":actual ? password : "","hide":hide,"verify":verify]
        if separate && paths.count>1 {
            results=[];reports=[];failures=[]
            pending=paths.map { path in
                var item=j
                item["paths"]=[path];item["name"]=leaf(path)
                return item
            }
            queueSize=pending.count;next();return
        }
        run(j)
    }
    func reload(){run(["mode":"list","paths":paths,"encoding":encoding,"password":readerSecret])}
    func fromArchive(_ action:String, selected:Bool=false){
        var job:Job=["mode":action,"paths":paths,"dest":dest,"clean":clean,"encoding":encoding,"password":readerSecret]
        if selected {
            if selection.isEmpty {return}
            job["selected"]=Array(selection)
        }
        if action=="preview" {
            guard let r=selectedRows.first,selection.count==1,!r.dir,!r.link,r.size<=33554432 else {
                return message("无法预览","请选择不超过 32 MB 的普通文件。")
            }
            let types=["png","jpeg","jpg","webp","tif","tiff","gif","heic","bmp","pdf","txt","md","csv","json","rtf","docx","pptx","xlsx","log","swift","py","html","xml","yaml"]
            guard types.contains(URL(fileURLWithPath:r.path).pathExtension.lowercased()) else {return message("此类型暂不支持预览","请先使用「提取所选」。")}
            closePreview()
            do {try fm.createDirectory(at:previewDir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])}
            catch {return message("无法创建预览目录",error.localizedDescription)}
            job["dest"]=previewDir.path
        }
        run(job)
    }
    func edit(_ action:String){
        var job:Job=["mode":"edit","action":action,"paths":paths,"dest":dest,"encoding":encoding,"selected":Array(selection)]
        switch action {
        case "add":
            let input=openDialog("添加到压缩包根目录",dirs:true,multi:true)
            if input.isEmpty{return}
            job["add"]=input
        case "rename":
            guard let r=selectedRows.first, let name=ask("重命名所选项目","将生成新压缩包，原包保持不变。",leaf(r.path)) else{return}
            job["newName"]=name
        case "remove":
            let a=NSAlert();a.messageText="从副本移除所选的 \(selection.count) 项？"
            a.informativeText="原包保持不变。若选择了文件夹，副本也会移除其内容。"
            a.addButton(withTitle:"生成副本");a.addButton(withTitle:"取消")
            guard a.runModal() == .alertFirstButtonReturn else{return}
        default:return
        }
        run(job)
    }
    func stop(){
        cancelling=true
        pending=[]
        taskText="正在取消并清理临时文件"
        if let p=process,p.isRunning { p.terminate() }
    }
    func next(){
        if !pending.isEmpty {
            var j=pending.removeFirst()
            if screen != .create {j["password"]=readerSecret}
            run(j)
        } else {
            readerSecret="";password="";confirm=""
            summary=failures.isEmpty ? (screen == .create ? "压缩完成" : quick ? "解压完成" : "完整性检查通过") : "部分项目未完成"
            reports+=failures
            screen = .finish
            if quick && failures.isEmpty && !results.isEmpty {
                reveal();NSApp.terminate(nil)
            }
        }
    }
    func reveal(){ NSWorkspace.shared.activateFileViewerSelecting(results.map{URL(fileURLWithPath:$0)}) }
    func run(_ job:Job) {
        guard !busy else{return}
        let engine=Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/QingEngine")
        if !fm.isExecutableFile(atPath:engine.path) {return message("轻压组件不完整","请重新安装轻压。")}
        let p=Process(),input=Pipe(),output=Pipe()
        p.executableURL=engine
        p.environment=["PATH":"/usr/bin:/bin","LANG":"en_US.UTF-8","LC_ALL":"en_US.UTF-8"]
        p.standardInput=input;p.standardOutput=output;p.standardError=FileHandle.nullDevice
        p.currentDirectoryURL=Bundle.main.resourceURL
        var data:Data
        do{
            data=try JSONSerialization.data(withJSONObject:job);data.append(10)
            try p.run()
        }catch{return message("无法启动任务",error.localizedDescription)}
        busy=true;progress = -1;taskText="准备中";process=p;cancelling=false
        let payload=data
        DispatchQueue.global(qos:.userInitiated).async {
            do {try input.fileHandleForWriting.write(contentsOf:payload)} catch {}
            try? input.fileHandleForWriting.close()
            var buffer=Data(), finalReply:Reply?
            let decoder=JSONDecoder()
            while true {
                let chunk=output.fileHandleForReading.availableData
                if chunk.isEmpty {break}
                buffer.append(chunk)
                while let pos=buffer.firstIndex(of:10) {
                    let line=buffer.prefix(upTo:pos)
                    if let r=try? decoder.decode(Reply.self,from:line){
                        if let status=r.status {
                            DispatchQueue.main.async { if !self.cancelling { self.taskText=status;self.progress=r.progress ?? -1 } }
                        } else { finalReply=r }
                    }
                    buffer.removeSubrange(...pos)
                }
            }
            p.waitUntilExit()
            let reply=finalReply ?? Reply(error:"操作中断，请检查可用空间和访问权限。")
            DispatchQueue.main.async {self.complete(job,reply)}
        }
    }
    func complete(_ job:Job,_ r:Reply){
        process=nil;busy=false
        let mode=job["mode"] as! String
        let item=(job["paths"] as? [String])?.first ?? ""
        if cancelling || r.cancelled==true {
            cancelling=false;queueSize=0
            if screen == .home {footer="已取消操作"}
            return
        }
        if r.needPassword==true && mode != "create" {
            if let answer=ask(leaf(item),r.error ?? "请输入密码。",secret:true), !answer.isEmpty {
                var retry=job;retry["password"]=answer;readerSecret=answer;run(retry)
            }else if queueSize>0{
                failures.append("\(leaf(item))  ·  已跳过");next()
            }else if mode=="list" && screen != .browse {reset()}
            return
        }
        if let why=r.error {
            if queueSize>0{failures.append(leaf(item)+"  ·  "+why);next();return}
            message("未能完成操作",why)
            if mode=="list" && screen != .browse {reset()}
            return
        }
        if queueSize>0 {
            results+=r.outputs ?? [];reports+=r.details ?? [];next();return
        }
        if let list=r.entries {
            rows=list;selection=[];query="";locked=r.encrypted ?? false;legacy=r.legacy ?? false
            if let s=r.source {paths=[s]}
            screen = .browse;return
        }
        if mode=="preview",let f=r.outputs?.first { showPreview(f);return }
        if mode=="test" {message("完整性检查通过",(r.details ?? []).joined(separator:"\n"));return}
        results=r.outputs ?? []
        if mode=="create" {
            password="";confirm="";summary="压缩完成";screen = .finish
        } else {
            footer=mode=="edit" ? "已保存副本" : "提取完成"
            reveal()
        }
    }
    func closePreview(){
        previewPanel?.orderOut(nil);previewPanel?.contentView=nil;previewPanel=nil;previewFile=nil
        try? fm.removeItem(at:previewDir)
    }
    func showPreview(_ path:String){
        let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:620,height:480),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        panel.title=selectedRows.first?.path ?? "预览"
        let view=QLPreviewView(frame:NSRect(x:0,y:0,width:620,height:480),style:.normal)!
        view.autostarts=true
        let url=URL(fileURLWithPath:path);previewFile=url;view.previewItem=url as NSURL
        panel.contentView=view;panel.isReleasedWhenClosed=false
        panel.center();panel.makeKeyAndOrderFront(nil);previewPanel=panel
    }
}

struct Mark:View {
    var body:some View {
        ZStack {
            RoundedRectangle(cornerRadius:12).fill(LinearGradient(colors:[Color(red:0.05,green:0.70,blue:0.62),teal],startPoint:.topLeading,endPoint:.bottomTrailing))
            Image(systemName:"archivebox.fill").font(.system(size:23,weight:.medium)).foregroundStyle(.white)
        }.frame(width:44,height:44)
    }
}
struct MainView:View {
    @ObservedObject var m:Model
    var title:String {
        switch m.screen {
        case .home: return "轻压"
        case .create:return "新建压缩包"
        case .browse:return m.paths.first.map(leaf) ?? "浏览压缩包"
        case .finish:return m.summary
        }
    }
    var sub:String {
        switch m.screen {
        case .home:return "本机压缩与解压  ·  ZIP、7Z、RAR、TAR"
        case .create:return m.separate ? "每项生成一个压缩包，保留已有文件" : "合并打包所选项目，保留源文件与已有压缩包"
        case .browse:return "\(m.rows.count) 项  ·  \(bytes(m.rows.reduce(0){$0+$1.size}))" + (m.locked ? "  ·  已加密" : "")
        case .finish:return m.failures.isEmpty ? "任务已完成，原文件保持不变" : "请检查下方说明"
        }
    }
    @ViewBuilder func section<Content:View>(@ViewBuilder _ content:()->Content)->some View {
        VStack(alignment:.leading,spacing:12){content()}
            .padding(16).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:13))
            .overlay(RoundedRectangle(cornerRadius:13).stroke(Color.primary.opacity(0.08)))
    }
    func item(_ icon:String,_ heading:String,_ note:String,_ action:String)->some View {
        Button{m.choose(action)} label:{
            HStack(spacing:14){
                Image(systemName:icon).font(.system(size:23)).foregroundStyle(teal)
                    .frame(width:48,height:48).background(teal.opacity(0.11),in:RoundedRectangle(cornerRadius:13))
                VStack(alignment:.leading,spacing:6){
                    Text(heading).font(.system(size:15,weight:.semibold))
                    Text(note).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName:"chevron.right").foregroundStyle(.tertiary)
            }.padding(17).frame(maxWidth:.infinity,minHeight:94)
                .background(.background,in:RoundedRectangle(cornerRadius:14))
                .overlay(RoundedRectangle(cornerRadius:14).stroke(.primary.opacity(0.09)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    var home:some View {
        VStack(spacing:14) {
            Spacer(minLength:6)
            VStack(spacing:10) {
                Image(systemName:"square.and.arrow.down.on.square").font(.system(size:36,weight:.regular)).foregroundStyle(teal)
                Text(m.over ? "松开以载入" : "将文件或文件夹拖到这里").font(.title3.weight(.semibold))
                Text("单个压缩包会打开目录，其他项目会进入压缩设置。").foregroundStyle(.secondary)
            }.padding(28).frame(maxWidth:.infinity,minHeight:158)
                .background(teal.opacity(m.over ? 0.15 : 0.045),in:RoundedRectangle(cornerRadius:15))
                .overlay(RoundedRectangle(cornerRadius:15).stroke(teal.opacity(0.45),style:StrokeStyle(lineWidth:1.3,dash:[7,5])))
            HStack(spacing:14){
                item("archivebox","新建压缩包","加密、分卷与压缩级别","create")
                item("folder.badge.plus","智能解压","在原位置解压，自动避开重名","extract")
            }
            HStack(spacing:14){
                item("list.bullet.rectangle","浏览与提取","按名称搜索、预览和选择文件","list")
                item("checkmark.shield","检查完整性","检测损坏和缺失的分卷","test")
            }
            Spacer()
            HStack(spacing:16) {
                Button{m.choose("windows")}label:{Label("压缩为 Windows 兼容 ZIP",systemImage:"folder.badge.gearshape")}
                Spacer()
                if !m.footer.isEmpty {Text(m.footer).foregroundStyle(.secondary)}
                Button{FinderActions.setup(true)}label:{Label("安装或修复访达右键菜单",systemImage:"cursorarrow.click.2")}
            }.buttonStyle(.borderless).font(.callout)
        }.onDrop(of:["public.file-url"],isTargeted:$m.over){ providers in
            var urls=[String]()
            let group=DispatchGroup()
            for p in providers{
                group.enter()
                p.loadObject(ofClass:NSURL.self){val,_ in
                    let url=val as? URL
                    DispatchQueue.main.async {if let u=url,u.isFileURL {urls.append(u.path)};group.leave()}
                }
            }
            group.notify(queue:.main){ if !m.busy {route(urls)} }
            return true
        }
    }
    func route(_ list:[String]){
        let ext=URL(fileURLWithPath:list.first ?? "").pathExtension.lowercased()
        let types=["zip","zipx","7z","rar","001","tar","gz","tgz","tbz","tbz2","bz2","xz","txz","zst","cab","iso","jar","xar","wim","lzma"]
        m.start(list.count==1 && types.contains(ext) ? "list":"create",list)
    }
    func key(_ s:String)->some View {Text(s).foregroundStyle(.secondary).frame(width:65,alignment:.leading)}
    var location:some View {
        HStack{
            key("保存位置")
            Image(systemName:"folder.fill").foregroundStyle(teal)
            Text((m.dest as NSString).abbreviatingWithTildeInPath).truncationMode(.middle).lineLimit(1).help(m.dest)
            Spacer()
            Button("更改…"){m.saveTo()}
        }
    }
    var formatArea:some View {
        section {
            HStack {
                key("打包项目")
                Text(m.paths.count==1 ? leaf(m.paths[0]) : "\(m.paths.count) 个项目").lineLimit(1).truncationMode(.middle)
                Spacer()
                if m.paths.count>1 {Toggle("每项单独压缩",isOn:$m.separate)}
                Button("查看清单"){m.showPaths.toggle()}.popover(isPresented:$m.showPaths){
                    List(m.paths,id:\.self){p in Text(p).lineLimit(1).truncationMode(.middle).help(p)}.frame(width:470,height:220)
                }
            }
            HStack{
                key("文件名称")
                if m.separate {Text("使用各项目的名称").foregroundStyle(.secondary);Spacer()}
                else {TextField("压缩包名称",text:$m.name).textFieldStyle(.roundedBorder)}
                Text("."+m.fmt).font(.body.monospaced()).foregroundStyle(.secondary)
            }
            location
            Divider()
            HStack{
                key("压缩格式")
                Picker("压缩格式",selection:$m.fmt){
                    ForEach(["zip","7z","tar","tar.gz","tar.xz","tar.bz2"],id:\.self){Text($0.uppercased()).tag($0)}
                }.pickerStyle(.segmented).labelsHidden()
            }
            HStack{
                key("压缩级别")
                Picker("压缩级别",selection:$m.level){
                    if m.canEncrypt {Text("仅存储").tag(0)}
                    Text("快速").tag(1);Text("标准").tag(5);Text("高压缩").tag(7);Text("极限").tag(9)
                }.labelsHidden().frame(width:126).disabled(m.fmt=="tar")
                Spacer()
                if m.canEncrypt {
                    Text("每卷大小").foregroundStyle(.secondary)
                    TextField("不分卷",text:$m.volume).textFieldStyle(.roundedBorder).frame(width:97)
                    Text("MB")
                    Menu("预设"){
                        Button("不分卷"){m.volume=""}
                        ForEach(["10","50","100","500","1024","2048","4095"],id:\.self){n in Button(n+" MB"){m.volume=n}}
                    }.frame(width:72)
                } else {Text("TAR 系列不支持加密和分卷").font(.callout).foregroundStyle(.secondary)}
            }
        }.onChange(of:m.fmt){ _,_ in if !m.canEncrypt && m.level==0 {m.level=5} }
    }
    var create:some View {
        VStack(alignment:.leading,spacing:13) {
            formatArea
            section {
                HStack(spacing:18) {
                    Toggle("过滤 Mac 附加文件",isOn:$m.clean)
                    Toggle("压缩后校验",isOn:$m.verify)
                    Spacer()
                    if m.canEncrypt {Toggle("AES-256 加密",isOn:$m.encrypt).toggleStyle(.switch).controlSize(.small)}
                }
                if m.canEncrypt && m.encrypt {
                    HStack {
                        SecureField("设置密码",text:$m.password).textFieldStyle(.roundedBorder)
                        SecureField("确认密码",text:$m.confirm).textFieldStyle(.roundedBorder)
                        if m.fmt=="7z" { Toggle("隐藏文件名",isOn:$m.hide) }
                    }
                }
                Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:0)
            HStack{
                Button("取消"){m.reset()}.keyboardShortcut(.cancelAction)
                Spacer()
                Button("开始压缩"){m.create()}.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
            }
        }
    }
    var hint:String{
        if m.canEncrypt && !m.volume.isEmpty {return "每组分卷保存在独立文件夹中。接收方需要收齐所有分卷，用轻压或 7-Zip 打开 .001。"}
        if m.canEncrypt && m.encrypt {return m.fmt=="zip" ? "ZIP 密码用半角英文、数字或符号。需要中文密码或隐藏文件名时请选择 7Z。":"密码不会保存。开启「隐藏文件名」后，浏览目录也需要密码。"}
        if m.fmt=="zip" {return "普通 ZIP 使用 UTF-8 文件名。会自动修正 Windows 不接受的字符，原件保持不变。"}
        return "在本机处理。打包时会自动修正不兼容的名称，已有同名压缩包会保留。"
    }
    var table:some View {
        Table(m.query.isEmpty ? m.rows : m.rows.filter{$0.path.localizedCaseInsensitiveContains(m.query)},selection:$m.selection){
            TableColumn("文件路径"){r in
                HStack(spacing:7){
                    Image(systemName:r.link ? "link" : r.dir ? "folder.fill" : r.encrypted ? "lock.doc" : "doc")
                        .foregroundStyle(r.dir ? teal : Color.secondary).frame(width:18)
                    Text(r.path).lineLimit(1).truncationMode(.middle).help(r.path)
                }
            }.width(min:220,ideal:410)
            TableColumn("大小"){r in Text(r.dir ? "—" : bytes(r.size)).monospacedDigit()}.width(min:62,ideal:85,max:120)
            TableColumn("修改日期"){r in Text(r.date).monospacedDigit().foregroundStyle(.secondary)}.width(148)
        }.alternatingRowBackgrounds(.enabled).clipShape(RoundedRectangle(cornerRadius:9))
    }
    var browse:some View {
        VStack(spacing:12){
            HStack(spacing:10){
                TextField("搜索文件或路径",text:$m.query).textFieldStyle(.roundedBorder)
                if m.zipSource {
                    Picker("编码",selection:$m.encoding){
                        Text("自动编码").tag(0);Text("简中 GBK").tag(936);Text("繁中 Big5").tag(950)
                        Text("日文 SJIS").tag(932);Text("UTF-8").tag(65001);Text("CP437").tag(437)
                    }.labelsHidden().frame(width:126).onChange(of:m.encoding){_,_ in if !m.busy && m.screen == .browse {m.reload()} }
                }
                Button("预览"){m.fromArchive("preview",selected:true)}.disabled(m.selection.count != 1)
                Button("校验"){m.fromArchive("test")}
                Menu("编辑副本"){
                    Button("添加文件或文件夹…"){m.edit("add")}
                    Button("重命名…"){m.edit("rename")}.disabled(m.selection.count != 1)
                    Button("移除所选项目…"){m.edit("remove")}.disabled(m.selection.isEmpty)
                }.frame(width:106).disabled(!m.editable).help("可编辑未加密的单卷 ZIP、7Z，另存为新包。")
            }
            table
            location
            HStack{
                Text(m.selection.isEmpty ? "按住 ⌘ 可多选" : "已选 \(m.selection.count) 项").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Toggle("过滤 Mac 附加文件",isOn:$m.clean)
                Button("提取所选"){m.fromArchive("extract",selected:true)}.disabled(m.selection.isEmpty).controlSize(.large)
                Button("解压全部"){m.fromArchive("extract")}.buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
    }
    var finish:some View {
        VStack(spacing:20) {
            Spacer()
            Image(systemName:m.failures.isEmpty ? "checkmark.circle.fill":"exclamationmark.triangle.fill")
                .font(.system(size:56)).foregroundStyle(m.failures.isEmpty ? teal : Color.orange)
            Text(m.results.count==1 && m.failures.isEmpty ? leaf(m.results[0]) : m.summary).font(.title2.weight(.semibold)).lineLimit(2)
            ScrollView {
                VStack(alignment:.leading,spacing:9){
                    ForEach(Array((m.results+m.reports).enumerated()),id:\.offset){_,s in Text(s).textSelection(.enabled).foregroundStyle(.secondary)}
                }
            }.frame(maxHeight:175)
            HStack(spacing:12){
                Button("返回首页"){m.reset()}.controlSize(.large)
                if !m.results.isEmpty {
                    Button("在访达中显示"){m.reveal()}.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
                }else{Button("完成"){NSApp.terminate(nil)}.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)}
            }
            Spacer()
        }.frame(maxWidth:.infinity)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:18){
            HStack(spacing:13){
                Mark()
                VStack(alignment:.leading,spacing:4){
                    Text(m.busy ? "轻压" : title).lineLimit(1).truncationMode(.middle).font(.system(size:21,weight:.bold))
                    Text(m.busy ? "正在本机处理" : sub).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button { HelpCenter.shared.show(model:m,topic:m.screen == .create ? "create" : m.screen == .browse ? "browse" : "start") } label: {
                    Label("使用帮助",systemImage:"questionmark.circle")
                }.buttonStyle(.borderless).help("打开离线使用指南（⌘/）")
                if !m.busy && m.screen != .home && m.screen != .finish {
                    Button{m.reset()}label:{Label("首页",systemImage:"house")}.buttonStyle(.borderless)
                }
            }
            if m.busy {
                Spacer()
                VStack(spacing:20){
                    Text(m.taskText).font(.title3.weight(.medium))
                    if m.queueSize>1 {Text("第 \(m.queueSize-m.pending.count) 个，共 \(m.queueSize) 个").foregroundStyle(.secondary)}
                    if m.progress>=0 {
                        ProgressView(value:Double(m.progress),total:100)
                        Text("\(m.progress)%").monospacedDigit()
                    } else {ProgressView().progressViewStyle(.linear)}
                    Button("取消任务"){m.stop()}.keyboardShortcut(.cancelAction)
                }.frame(maxWidth:390).frame(maxWidth:.infinity)
                Spacer()
            }else{
                switch m.screen {
                case .home:home
                case .create:create
                case .browse:browse
                case .finish:finish
                }
            }
        }.padding(.horizontal,26).padding(.vertical,22)
            .frame(minWidth:760,maxWidth:.infinity,minHeight:575,maxHeight:.infinity,alignment:.topLeading)
            .background(Color(nsColor:.windowBackgroundColor)).tint(teal)
    }
}

final class AppMain:NSObject,NSApplicationDelegate,NSWindowDelegate {
    let model=Model()
    var window:NSWindow!
    var input=[String]()
    func applicationDidFinishLaunching(_ note:Notification) {
        let appMenu=NSMenu()
        let main=NSMenu()
        main.addItem(withTitle:"轻压",action:nil,keyEquivalent:"").submenu=appMenu
        appMenu.addItem(withTitle:"关于轻压",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        appMenu.addItem(withTitle:"安装或修复访达右键菜单…",action:#selector(installActions),keyEquivalent:"").target=self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle:"隐藏轻压",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        appMenu.addItem(withTitle:"退出轻压",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let file=NSMenu(title:"文件")
        main.addItem(withTitle:"文件",action:nil,keyEquivalent:"").submenu=file
        file.addItem(withTitle:"新建压缩包…",action:#selector(newArchive),keyEquivalent:"n").target=self
        file.addItem(withTitle:"打开压缩包…",action:#selector(openArchive),keyEquivalent:"o").target=self
        file.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        let edit=NSMenu(title:"编辑")
        main.addItem(withTitle:"编辑",action:nil,keyEquivalent:"").submenu=edit
        for (title,sel,key) in [("撤销","undo:","z"),("剪切","cut:","x"),("拷贝","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")]{
            edit.addItem(withTitle:title,action:NSSelectorFromString(sel),keyEquivalent:key)
        }
        let help=NSMenu(title:"帮助")
        main.addItem(withTitle:"帮助",action:nil,keyEquivalent:"").submenu=help
        let guide=help.addItem(withTitle:"轻压使用指南",action:#selector(openHelp(_:)),keyEquivalent:"/")
        guide.keyEquivalentModifierMask=[.command]
        guide.target=self;guide.representedObject="start"
        help.addItem(.separator())
        for (title,id) in [("换一台 Mac 安装","move"),("维护与卸载","maintain"),("常见问题","faq"),("版本与组件","about")] {
            let link=help.addItem(withTitle:title,action:#selector(openHelp(_:)),keyEquivalent:"")
            link.representedObject=id
            link.target=self
        }
        NSApp.mainMenu=main
        NSApp.helpMenu=help
        let controller=NSHostingController(rootView:MainView(m:model))
        window=NSWindow(contentViewController:controller)
        window.title="轻压";window.styleMask=[.titled,.closable,.miniaturizable,.resizable]
        window.setContentSize(NSSize(width:798,height:592))
        window.contentMinSize=NSSize(width:760,height:575)
        window.isReleasedWhenClosed=false
        window.delegate=self;window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        let args=CommandLine.arguments
        if let i=args.firstIndex(of:"--qing"), i+2<args.count {
            let paths=Array(args[(i+2)...]).filter{$0.hasPrefix("/")}
            model.start(args[i+1],paths)
        } else if !input.isEmpty { model.start("list",input) }
        else {DispatchQueue.main.async {FinderActions.setup()}}
    }
    func application(_ application:NSApplication, open urls:[URL]){
        input=urls.filter{$0.isFileURL}.map{$0.path}
        if window != nil && !model.busy {model.start("list",input);window.makeKeyAndOrderFront(nil)}
    }
    @objc func openHelp(_ sender:NSMenuItem) {
        HelpCenter.shared.show(model:model,topic:sender.representedObject as? String)
    }
    @objc func installActions(){if !model.busy {FinderActions.setup(true)}}
    @objc func newArchive(){if !model.busy {model.choose("create")}}
    @objc func openArchive(){if !model.busy {model.choose("list")}}
    func windowShouldClose(_ sender:NSWindow)->Bool {
        if model.busy {model.stop();return false};return true
    }
    func windowWillClose(_ note:Notification) {
        if (note.object as? NSWindow) === window {HelpCenter.shared.close()}
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {true}
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        if model.busy {model.stop();return .terminateCancel}
        return .terminateNow
    }
    func applicationWillTerminate(_ notification:Notification){model.closePreview()}
}
@main struct QingLaunch {
    static func main() {
        let args=CommandLine.arguments
        if args.count==2 && args[1]=="--install-actions" {
            do {
                let count=try FinderActions.install()
                FinderActions.refresh()
                print("Updated Finder services",count)
            }catch {print(error.localizedDescription);exit(1)}
            return
        }
        let app=NSApplication.shared
        let delegate=AppMain()
        app.setActivationPolicy(.regular)
        app.delegate=delegate
        withExtendedLifetime(delegate){app.run()}
    }
}
