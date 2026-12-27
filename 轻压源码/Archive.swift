import Foundation
import Darwin
let compound=[".tar.gz",".tar.bz2",".tar.xz",".tar.zst",".tgz",".tbz",".tbz2",".txz",".tzst"]
func firstPart(_ p:URL)->URL {
    let name=p.lastPathComponent
    var v=name.rx(#"(?i)(\.(?:zip|7z|tar(?:\.[a-z0-9]+)?))\.\d{3,}$"#,"$1.001")
        .rx(#"(?i)\.z\d{2}$"#,".zip").rx(#"(?i)\.r\d{2}$"#,".rar")
    if let range=v.range(of:#"(?i)(?<=\.part)[0-9]+(?=\.rar$)"#,options:.regularExpression) {
        v.replaceSubrange(range,with:String(repeating:"0",count:v[range].count-1)+"1")
    }
    return p.deletingLastPathComponent()/v
}
func stem(_ p:URL)->String {
    let name=p.lastPathComponent.rx(#"(?i)(\.(?:zip|7z))\.\d{3,}$"#,"$1").rx(#"(?i)\.part\d+\.rar$"#,".rar")
    if let ext=compound.first(where:{name.lowercased().hasSuffix($0)}) {return String(name.dropLast(ext.count))}
    return (name as NSString).deletingPathExtension
}
func tag(_ url:URL)throws->Data? {
    var bytes=[UInt8](repeating:0,count:65536)
    let n=getxattr(url.path,"com.apple.quarantine",&bytes,bytes.count,0,XATTR_NOFOLLOW)
    if n>=0 {return Data(bytes.prefix(n))}
    if errno==ENOATTR || errno==ENOTSUP {return nil}
    throw io(url.path)
}
func mark(_ url:URL,_ data:Data?)throws {
    guard let data=data else {return}
    let rc=data.withUnsafeBytes{setxattr(url.path,"com.apple.quarantine",$0.baseAddress,data.count,0,XATTR_NOFOLLOW)}
    guard rc==0 else {throw bad("无法在此磁盘保留下载文件的安全标记，请换到本机目录。")}
}
func cleanTree(_ root:URL,_ quarantine:Data?,_ clean:Bool,_ files:inout [URL])throws {
    for p in try contents(root) {
        try check()
        let st=try status(p)
        if st.folder {try cleanTree(p,quarantine,clean,&files)}
        else if !st.plain || st.st_nlink>1 {throw bad("发现链接或特殊文件，已停止解压。")}
        if clean,try junk(p,st) {try fm.removeItem(at:p);continue}
        if st.plain {
            if files.count<2 {files.append(p)}
            try mark(p,quarantine)
        }
    }
    try mark(root,quarantine)
}
struct Entry {
    let path:String,dir:Bool,link:Bool,size:Int64,locked:Bool,row:Map
    init(_ d:[String:String])throws {
        let path=(d["Path"] ?? "").replacingOccurrences(of:"\\",with:"/")
        guard !path.isEmpty,!path.hasPrefix("/"),!path.split(separator:"/").contains(".."),
              !path.matches(#"^[A-Za-z]:|[\x00-\x1f]"#) else {throw bad("压缩包中含有不安全的路径，已停止。")}
        let attr=d["Attributes"] ?? ""
        let mode=(d["Mode"] ?? "").isEmpty ? String(attr.split(separator:" ").last ?? "") : d["Mode"]!
        dir=d["Folder"]=="+" || attr.hasPrefix("D") || mode.hasPrefix("d")
        link = !(d["Symbolic Link"] ?? "").isEmpty || !(d["Hard Link"] ?? "").isEmpty || mode.matches("^[lbpcs][rwxStTs-]{9}")
        locked=d["Encrypted"]=="+"
        size=Int64(d["Size"] ?? "0") ?? 0
        self.path=path
        row=["path":path,"size":size,"dir":dir,"link":link,"encrypted":locked,
             "date":String((d["Modified"] ?? "").prefix(16)),"method":d["Method"] ?? ""]
    }
}
func parse(_ list:String)throws->[Entry] {
    var rows=[Entry](), d=[String:String]()
    for line in list.components(separatedBy:"\n")+[""] {
        if line.isEmpty {
            if d["Path"] != nil {
                rows.append(try Entry(d))
                if rows.count>300000 {throw bad("文件条目超过 30 万，请分批处理。")}
            }
            d=[:];continue
        }
        guard let sep=line.range(of:" = ") else {continue}
        let k=String(line[..<sep.lowerBound])
        if d[k] != nil && ["Size","Path","Attributes"].contains(k) {throw bad("压缩包目录格式异常。")}
        d[k]=String(line[sep.upperBound...])
    }
    var total:Int64=0
    for r in rows {
        guard r.size>=0,r.size<=Int64.max-total else {throw bad("压缩包大小异常。")}
        total+=r.size
    }
    return rows
}
struct Request {
    let job:Map,mode:String,pwd:String,clean:Bool,paths:[URL],selected:[String]
    init(_ data:Map)throws {
        job=data;mode=data["mode"] as? String ?? ""
        clean=data["clean"] as? Bool ?? true
        pwd=data["password"] as? String ?? ""
        selected=data["selected"] as? [String] ?? []
        let names=data["paths"] as? [String] ?? []
        guard !names.isEmpty,names.allSatisfy({$0.hasPrefix("/") && !$0.contains("\0")}) else {throw bad("请选择文件或文件夹。")}
        paths=names.map(file)
        if pwd.utf8.count>1000 || pwd.utf8.contains(where:{$0==10 || $0==13 || $0==0}) {throw bad("密码不能包含换行符或超过 1000 字节。")}
    }
    func create(_ dest:URL,_ temp:URL)throws->URL {
        if mode=="windows" {
            progress("正在创建 Windows 兼容 ZIP")
            let archive=temp/"windows.zip"
            try CleanZIP(archive).write(paths[0])
            try run(["t","--",archive.path],temp,"正在校验新压缩包")
            return try publish(archive,dest,windows(paths[0].lastPathComponent),".zip")
        }
        let fmt=job["format"] as? String ?? "zip",level=job["level"] as? Int ?? 5,vol=job["volume"] as? Int ?? 0
        guard ["zip","7z","tar","tar.gz","tar.xz","tar.bz2"].contains(fmt),[0,1,3,5,7,9].contains(level),(0...1048576).contains(vol)
            else {throw bad("压缩参数无效。")}
        if fmt=="zip" && (pwd.utf8.count>99 || pwd.utf8.contains(where:{!(32...126).contains($0)})) {
            throw bad("ZIP 密码请使用不超过 99 位的半角英文、数字、空格或符号。中文密码请选择 7Z 格式。")
        }
        if (vol>0 || !pwd.isEmpty) && !["zip","7z"].contains(fmt) {throw bad("只有 ZIP 和 7Z 支持密码和分卷。")}
        var raw=(job["name"] as? String ?? "").tidy
        if raw.isEmpty {raw=paths.count==1 ? paths[0].lastPathComponent : "归档"}
        if raw.lowercased().hasSuffix("."+fmt) {raw=String(raw.dropLast(fmt.count+1))}
        var name=windows(raw.isEmpty ? "归档":raw)
        if name.hasPrefix(".") {name="归档"+name}
        while name.utf8.count>220 {name.removeLast()}
        progress("正在整理文件与兼容名称")
        let scratch=pwd.isEmpty ? temp : try temporary(fm.temporaryDirectory.resolvingSymlinksInPath())
        defer {if scratch != temp {try? fm.removeItem(at:scratch)}}
        if paths.contains(where:{within(scratch,$0)}) {throw bad("不能把临时目录打包进自身。")}
        let source=scratch/"in",output=temp/"out"
        let count=try stage(paths,source,clean)
        if count==0 && !pwd.isEmpty {throw bad("只有空目录，无法对文件内容进行加密。")}
        try mkdir(output)
        let archive=output/(name+"."+fmt)
        var flags=["-sse","-mmt=4"]
        if fmt=="zip" {flags += [level==0 ? "-mm=Copy":"-mm=Deflate","-mcu=on","-mtc=off"]}
        if !pwd.isEmpty {
            flags.append("-p")
            if fmt=="zip" {flags.append("-mem=AES256")}
            else if job["hide"] as? Bool != false {flags.append("-mhe=on")}
        }
        if vol>0 {flags.append("-v\(vol)m")}
        if let codec=["tar.gz":"gzip","tar.xz":"xz","tar.bz2":"bzip2"][fmt] {
            let tar=temp/"payload.tar"
            try run(["a","-ttar","-sse","--",tar.path,"."],temp,"正在打包 TAR",cwd:source)
            try run(["a","-t"+codec,"-mx\(max(1,level))","--",archive.path,tar.path],temp,"正在压缩 TAR")
        }else{
            if fmt != "tar" {flags.append("-mx\(level)")}
            try run(["a","-t"+fmt]+flags+["--",archive.path,"."],temp,"正在压缩",cwd:source,password:pwd)
        }
        let first=vol>0 ? file(archive.path+".001"):archive
        guard existing(first) else {throw bad("压缩结果不完整。")}
        if job["verify"] as? Bool != false {try run(["t","--",first.path],temp,"正在校验新压缩包",password:pwd)}
        return try vol>0 ? publish(output,dest,name+" 分卷"):publish(archive,dest,name,"."+fmt)
    }
    func selection(_ rows:[Entry])throws->[Entry] {
        if selected.isEmpty {return rows}
        let wanted=Set(selected)
        guard wanted.isSubset(of:Set(rows.map{$0.path})) else {throw bad("压缩包目录已变化，请重新打开。")}
        return rows.filter{r in
            var p=r.path
            while !p.isEmpty {
                if wanted.contains(p) {return true}
                guard let idx=p.lastIndex(of:"/") else {return false}
                p=String(p[..<idx])
            }
            return false
        }
    }
    func pickList(_ temp:URL)throws->[String] {
        if selected.isEmpty {return []}
        let list=temp/"selected.txt"
        try Data((selected.joined(separator:"\n")+"\n").utf8).write(to:list)
        return ["-scsUTF-8","-i@"+list.path]
    }
    func extract(_ p:URL,_ source:URL,_ dest:URL,_ temp:URL,_ rows:[Entry])throws->URL {
        let items=try selection(rows)
        if items.isEmpty {throw bad("压缩包中没有可提取的内容。")}
        if items.contains(where:{$0.link}) {throw bad("检测到链接或特殊文件。可只选择普通文件提取。")}
        if pwd.isEmpty && items.contains(where:{$0.locked}) {throw Failure.password("请输入压缩包密码。")}
        if items.reduce(Int64(0),{$0+$1.size})>space(temp) {throw bad("目标磁盘可用空间不足。")}
        if mode=="preview" && (items.count != 1 || items[0].dir || items[0].size>33554432) {throw bad("仅能预览不超过 32 MB 的单个文件。")}
        var root=temp/"out"
        try mkdir(root)
        let flags=["x","-y","-aou","-snl-","-snh-","-sns-","-o"+root.path]
        let picks=try pickList(temp)
        try run(flags+picks+["--",source.path],temp,"正在解压",password:pwd)
        progress("正在检查解压结果")
        var files=[URL]()
        try cleanTree(root,tag(p),clean && selected.isEmpty,&files)
        let content=try contents(root)
        guard !content.isEmpty else {throw bad("没有提取到文件，请检查目录选择。")}
        if mode=="preview" {
            guard files.count==1,try status(files[0]).st_size<=33554432 else {throw bad("请仅选择一个普通文件预览。")}
            return try publish(files[0],dest,"预览","."+files[0].pathExtension)
        }
        var name=stem(p)
        if name.isEmpty || name.hasPrefix(".") {name="解压文件"+name}
        if content.count==1,selected.isEmpty,content[0].lastPathComponent.key==name.key,try status(content[0]).folder {root=content[0]}
        if [".app",".workflow",".bundle",".plugin",".pkg",".framework",".kext"].contains(where:{name.lowercased().hasSuffix($0)}) {name+=" 解压"}
        return try publish(root,dest,name)
    }
    func edit(_ p:URL,_ dest:URL,_ temp:URL,_ rows:[Entry],_ locked:Bool)throws->URL {
        let ext=p.pathExtension.lowercased()
        if locked || !["zip","7z"].contains(ext) || (ext=="zip" && existing(p.deletingPathExtension().appendingPathExtension("z01"))) {
            throw bad("仅能编辑未加密、未分卷的 ZIP 或 7Z 文件。")
        }
        if rows.contains(where:{$0.link}) {throw bad("含链接的压缩包不能直接编辑。")}
        let items=try selection(rows),new=temp/("new."+ext)
        progress("正在创建可编辑副本")
        try fm.copyItem(at:p,to:new)
        guard try status(new).plain else {throw bad("请选择普通文件。")}
        _=chmod(new.path,0o600)
        switch job["action"] as? String {
        case "add":
            let add=(job["add"] as? [String] ?? []).map(file)
            guard !add.isEmpty,!add.contains(where:{within(temp,$0)}) else {throw bad("请避免重复打包输出目录。")}
            let reserved=Set(rows.map{String($0.path.prefix(while:{$0 != "/"})).key})
            let src=temp/"more"
            try stage(add,src,true,true,reserved)
            try run(["a","-sse","--",new.path,"."],temp,"正在将文件添加到副本",cwd:src)
        case "remove":
            guard !selected.isEmpty,items.count<rows.count else {throw bad("请在压缩包内至少保留一项。")}
            try run(["d"]+pickList(temp)+["--",new.path],temp,"正在从副本移除所选内容")
        case "rename":
            let raw=(job["newName"] as? String ?? "").tidy
            guard selected.count==1,!raw.isEmpty else {throw bad("请选择一个项目并输入新名称。")}
            let old=selected[0]
            let target=String(old.prefix((old.lastIndex(of:"/").map{old.distance(from:old.startIndex,to:$0)+1}) ?? 0))+windows(raw)
            if target==old || rows.contains(where:{$0.path != old && $0.path.key==target.key}) {throw bad("请指定一个未被使用的名称。")}
            try run(["rn","--",new.path,old,target],temp,"正在修改副本中的名称")
        default:throw bad("请检查编辑选项。")
        }
        try run(["t","--",new.path],temp,"正在校验修改后的副本")
        try mark(new,tag(p))
        return try publish(new,dest,stem(p)+" 编辑版","."+ext)
    }
    func execute()throws->Map {
        let creating=mode=="create" || mode=="windows"
        let p=creating ? paths[0] : firstPart(paths[0])
        guard existing(p) else {throw bad("找不到文件或分卷的第一卷。\n"+p.path)}
        var dest=p.deletingLastPathComponent()
        if let d=job["dest"] as? String,!d.isEmpty {dest=file(d)}
        if ["list","test"].contains(mode) {dest=fm.temporaryDirectory}
        dest=dest.resolvingSymlinksInPath()
        if creating && paths.contains(where:{within(dest,$0)}) {throw bad("保存位置不能在要压缩的文件夹内。")}
        if !creating,try !status(p).plain {throw bad("请选择普通压缩文件。")}
        let temp=try temporary(dest)
        defer {try? fm.removeItem(at:temp)}
        if creating {return ["outputs":[try create(dest,temp).path]]}
        var src=try legacyZIP(p,temp,job["encoding"] as? Int ?? 0)
        let legacy=src != p
        if compound.contains(where:{p.lastPathComponent.lowercased().hasSuffix($0)}) {
            src=temp/"inside.tar"
            let out=try outputFile(src)
            defer {try? out.close()}
            try run(["x","-so","--",p.path],temp,"正在读取 TAR 内容",stream:out)
        }
        let raw=try run(["l","-ba","-slt","--",src.path],temp,"正在读取目录",password:pwd,listing:true)
        let rows=try parse(raw)
        let encrypted=raw.contains("Enter password:") || rows.contains{$0.locked}
        switch mode {
        case "list":
            guard Set(rows.map{$0.path}).count==rows.count else {throw bad("包内有完全同名的条目。请使用「智能解压」全部提取并自动编号。")}
            return ["entries":rows.map{$0.row},"encrypted":encrypted,"source":p.path,"legacy":legacy]
        case "test":
            if encrypted && pwd.isEmpty {throw Failure.password("请输入压缩包密码。")}
            try run(["t","--",src.path],temp,"正在检查完整性",password:pwd)
            return ["details":["\(p.lastPathComponent)  ·  \(rows.count) 项"]]
        case "edit":
            if legacy {throw bad("请先解压旧编码 ZIP，再重新打包为 UTF-8 ZIP。")}
            return ["outputs":[try edit(p,dest,temp,rows,encrypted).path]]
        case "extract","preview":
            return ["outputs":[try extract(p,src,dest,temp,rows).path]]
        default:throw bad("不支持的操作。")
        }
    }
}
@main struct Engine {
    static func main() {
        umask(0o077)
        signal(SIGPIPE,SIG_IGN)
        signal(SIGTERM){_ in stopped=1}
        do {
            guard let job=try JSONSerialization.jsonObject(with:FileHandle.standardInput.readDataToEndOfFile()) as? Map else {throw bad("无效的任务。")}
            var result=try Request(job).execute()
            result["done"]=true;emit(result)
        } catch Failure.cancelled {emit(["cancelled":true])}
        catch Failure.password(let why) {emit(["needPassword":true,"error":why])}
        catch Failure.error(let why) {emit(["error":why])}
        catch {emit(["error":error.localizedDescription])}
    }
}
