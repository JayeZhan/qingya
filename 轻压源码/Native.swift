import Foundation
import Darwin

typealias Map = [String:Any]
let fm = FileManager.default
let me = URL(fileURLWithPath:CommandLine.arguments[0]).resolvingSymlinksInPath()
let tool = me.deletingLastPathComponent().appendingPathComponent("7zz")
func / (root:URL, name:String) -> URL { root.appendingPathComponent(name,isDirectory:false) }
func file(_ path:String)->URL { URL(fileURLWithPath:path,isDirectory:false) }
// Foundation silently filters ._ files including ordinary user content.
func contents(_ folder:URL)throws->[URL] {
    let fd=open(folder.path,O_DIRECTORY|O_NOFOLLOW|O_RDONLY)
    guard fd>=0 else {throw io(folder.path)}
    guard let dir=fdopendir(fd) else {close(fd);throw io(folder.path)}
    defer {closedir(dir)}
    var result=[URL]()
    while true {
        errno=0
        guard let row=readdir(dir) else {
            if errno != 0 {throw io(folder.path)}
            return result
        }
        let name=withUnsafePointer(to:&row.pointee.d_name){ pointer in
            pointer.withMemoryRebound(to:CChar.self,capacity:1024){String(validatingUTF8:$0)}
        }
        guard let name=name else {throw bad("存在无效文件名。")}
        if name != "." && name != ".." {result.append(folder/name)}
    }
}
func mkdir(_ path:URL)throws {try fm.createDirectory(at:path,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])}
func existing(_ url:URL)->Bool { fm.fileExists(atPath:url.path) }
func within(_ path:URL,_ parent:URL)->Bool {
    let a=path.resolvingSymlinksInPath().standardizedFileURL.path
    let b=parent.resolvingSymlinksInPath().standardizedFileURL.path
    return b=="/" || a==b || a.hasPrefix(b+"/")
}
enum Failure:Error { case error(String), password(String), cancelled }
func bad(_ s:String)->Failure {.error(s)}
func io(_ name:String)->Failure {
    let code=errno
    return bad(code==ENOSPC ? "磁盘空间不足。" : "\(name)\n"+String(cString:strerror(code)))
}
func emit(_ body:Map) {
    if var data=try? JSONSerialization.data(withJSONObject:body,options:[.withoutEscapingSlashes]) {
        data.append(10)
        try? FileHandle.standardOutput.write(contentsOf:data)
    }
}
func progress(_ title:String,_ pct:Int = -1) {emit(["status":title,"progress":pct])}
var stopped:Int32=0
func check()throws {if stopped != 0 {throw Failure.cancelled}}
func status(_ p:URL)throws->stat {
    var result=stat()
    guard lstat(p.path,&result)==0 else {throw io(p.path)}
    return result
}
extension stat {
    var folder:Bool { st_mode & S_IFMT == S_IFDIR }
    var plain:Bool { st_mode & S_IFMT == S_IFREG }
}
func readSource(_ path:URL,_ st:stat)throws->FileHandle {
    let fd=open(path.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK)
    guard fd>=0 else {throw io(path.path)}
    var now=stat()
    guard fstat(fd,&now)==0,now.plain,now.st_dev==st.st_dev,now.st_ino==st.st_ino else {
        close(fd);throw bad("源文件发生变化，请重新选择。")
    }
    return FileHandle(fileDescriptor:fd,closeOnDealloc:true)
}
func verifySource(_ f:FileHandle,_ st:stat)throws {
    var now=stat()
    guard fstat(f.fileDescriptor,&now)==0, now.st_size==st.st_size,
          now.st_mtimespec.tv_sec==st.st_mtimespec.tv_sec,
          now.st_mtimespec.tv_nsec==st.st_mtimespec.tv_nsec else {throw bad("文件在读取时发生变化，请重试。")}
}
func outputFile(_ url:URL)throws->FileHandle {
    let fd=open(url.path,O_CREAT|O_EXCL|O_RDWR|O_NOFOLLOW,0o600)
    guard fd>=0 else {throw io(url.path)}
    return FileHandle(fileDescriptor:fd,closeOnDealloc:true)
}
func space(_ url:URL)->Int64 {
    var info=statfs()
    return statfs(url.path,&info)==0 ? Int64(info.f_bavail)*Int64(info.f_bsize) : Int64.max
}
extension String {
    var nfc:String {precomposedStringWithCanonicalMapping}
    var key:String {nfc.folding(options:.caseInsensitive,locale:Locale(identifier:"en_US_POSIX"))}
    func rx(_ exp:String,_ value:String)->String {replacingOccurrences(of:exp,with:value,options:.regularExpression)}
    func matches(_ exp:String)->Bool {range(of:exp,options:.regularExpression) != nil}
    var tidy:String {trimmingCharacters(in:.whitespacesAndNewlines)}
}
func fit(_ value:String,_ suffix:String="",_ ext:String="")->String {
    var stem=value
    while !stem.isEmpty && (stem+suffix+ext).utf8.count>255 {stem.removeLast()}
    return (stem.isEmpty ? "_" : stem)+suffix+ext
}
func windows(_ name:String)->String {
    var s=name.nfc.rx(#"[\x00-\x1f<>:"/\\|?*]"#,"_").rx(#"[ .]+$"#,"_")
    if s.matches(#"(?i)^(CON|PRN|AUX|NUL|CLOCK\$|CONIN\$|CONOUT\$|(?:COM|LPT)[0-9¹²³]) *(\.|$)"#) {s="_"+s}
    return fit(s)
}
func unique(_ name:String,_ used:inout Set<String>)->String {
    var n=1, result=name
    let e=(name as NSString).pathExtension
    let ext=e.utf8.count<240 && !e.isEmpty ? "."+e : ""
    while !used.insert(result.key).inserted {
        n+=1
        result=fit(String(name.dropLast(ext.count))," (\(n))",ext)
    }
    return result
}
let hidden:Set<String>=["__MACOSX",".Spotlight-V100",".fseventsd",".Trashes",".TemporaryItems",".DocumentRevisions-V100"]
func junk(_ p:URL,_ st:stat)throws->Bool {
    let name=p.lastPathComponent
    if st.folder {return hidden.contains(name)}
    if name==".DS_Store" || name=="Icon\r" {return true}
    if name.hasPrefix("._") && st.plain {
        let f=try readSource(p,st)
        defer {try? f.close()}
        let bytes=[UInt8](try f.read(upToCount:8) ?? Data())
        return bytes==[0,5,22,7,0,1,0,0] || bytes==[0,5,22,7,0,2,0,0]
    }
    return false
}
struct Item {let path:URL, st:stat, name:String}
func inputs(_ paths:[URL],_ clean:Bool,_ reserved:Set<String>=[])throws->[Item] {
    var items=[Item](),used=reserved
    for p in paths {
        try check()
        let st=try status(p)
        guard st.folder || st.plain else {throw bad("无法压缩符号链接或特殊文件。\n"+p.path)}
        if clean,try junk(p,st) {continue}
        items.append(Item(path:p,st:st,name:windows(p.lastPathComponent)))
    }
    items.sort { a,b in
        let x=(a.name != a.path.lastPathComponent), y=(b.name != b.path.lastPathComponent)
        return x==y ? a.path.path<b.path.path : y
    }
    return items.map { Item(path:$0.path,st:$0.st,name:unique($0.name,&used)) }
}
@discardableResult
func stage(_ paths:[URL],_ root:URL,_ clean:Bool,_ top:Bool=true,_ reserved:Set<String>=[])throws->Int {
    try mkdir(root)
    let items=try inputs(paths,clean,reserved)
    if top && items.isEmpty {throw bad("没有需要打包的文件。")}
    var count=0
    for item in items {
        try check()
        let dst=root/item.name
        if item.st.folder {
            count += try stage(contents(item.path),dst,clean,false)
        }else{
            let src=try readSource(item.path,item.st)
            let out=try outputFile(dst)
            defer {try? src.close(); try? out.close()}
            while let block=try src.read(upToCount:1024*1024), !block.isEmpty {
                try check();try out.write(contentsOf:block)
            }
            try verifySource(src,item.st)
            guard try out.offset()==item.st.st_size else {throw bad("文件未完全复制。")}
            try out.close()
            _=chmod(dst.path,(item.st.st_mode & 0o777) | 0o400)
            count+=1
        }
        var times=[item.st.st_atimespec,item.st.st_mtimespec]
        _=utimensat(AT_FDCWD,dst.path,&times,0)
    }
    return count
}
func publish(_ p:URL,_ dest:URL,_ name:String,_ ext:String="")throws->URL {
    try check()
    var n=1
    while true {
        let target=dest/fit(name,n==1 ? "" : " \(n)",ext)
        if renamex_np(p.path,target.path,UInt32(RENAME_EXCL))==0 {return target}
        if errno != EEXIST {throw io(target.path)}
        n+=1
    }
}
func temporary(_ dest:URL)throws->URL {
    let p=dest/(".qingya-"+UUID().uuidString)
    try mkdir(p);return p
}

let rules = """
(version 1)
(allow default)
(deny network*)
(deny file-write*)
(allow file-write* (subpath (param "OUT")) (literal "/dev/null"))
"""
@discardableResult
func run(_ args:[String],_ temp:URL,_ title:String,cwd:URL?=nil,password:String="",listing:Bool=false,stream:FileHandle?=nil)throws->String {
    try check()
    progress(title)
    let p=Process(),input=Pipe(),output=Pipe(),err=Pipe()
    guard let real=realpath(temp.path,nil) else {throw io(temp.path)}
    defer {free(real)}
    p.executableURL=file("/usr/bin/sandbox-exec")
    p.arguments=["-D","OUT="+String(cString:real),"-p",rules,tool.path,args[0],"-sccUTF-8","-spd","-bse2",listing ? "-bsp0":"-bsp2"]+Array(args.dropFirst())
    p.currentDirectoryURL=cwd ?? temp
    p.environment=["PATH":"/usr/bin:/bin","LANG":"en_US.UTF-8","LC_ALL":"en_US.UTF-8","HOME":temp.path,"TMPDIR":temp.path]
    p.standardInput=input;p.standardError=err
    if let f=stream {p.standardOutput=f} else {p.standardOutput=output}
    try p.run()
    defer {if p.isRunning {kill(p.processIdentifier,SIGKILL);p.waitUntilExit()}}
    if !password.isEmpty {try? input.fileHandleForWriting.write(contentsOf:Data((password+"\n").utf8))}
    try? input.fileHandleForWriting.close()
    var fds=[pollfd(fd:stream==nil ? output.fileHandleForReading.fileDescriptor : -1,events:Int16(POLLIN),revents:0),
             pollfd(fd:err.fileHandleForReading.fileDescriptor,events:Int16(POLLIN),revents:0)]
    var buffers=[Data(),Data()],buf=[UInt8](repeating:0,count:65536),last=0.0
    while fds[0].fd>=0 || fds[1].fd>=0 {
        try check()
        let n=poll(&fds,2,200)
        if n<0 {if errno==EINTR {continue};throw io("读取输出失败")}
        for i in 0...1 where fds[i].revents != 0 {
            let count=read(fds[i].fd,&buf,buf.count)
            if count<0 && errno==EINTR {continue}
            if count<=0 {fds[i].fd = -1;continue}
            buffers[i].append(buf,count:count)
            if listing && i==0 {
                if buffers[i].count>128*1024*1024 {throw bad("压缩包目录太大。")}
            }else{
                if buffers[i].count>65536 {buffers[i]=Data(buffers[i].suffix(32768))}
                if i==1 && Date.timeIntervalSinceReferenceDate-last>0.12,
                   let pct=buf[..<count].lastIndex(of:37) {
                    let digits=buf[..<pct].reversed().prefix(3).prefix{(48...57).contains($0)}
                    if let num=Int(String(decoding:digits.reversed(),as:UTF8.self)) {
                        progress(title,min(num,100));last=Date.timeIntervalSinceReferenceDate
                    }
                }
            }
        }
        if !listing && space(temp)<64*1024*1024 {throw bad("目标磁盘剩余空间过少，操作已停止。")}
    }
    p.waitUntilExit();try check()
    let text=String(decoding:buffers[0],as:UTF8.self)
    if p.terminationStatus != 0 {
        let reason=String(decoding:buffers[1],as:UTF8.self)+"\n"+text.suffix(1800)
        let lower=reason.lowercased()
        if lower.contains("unexpected end") || lower.contains("missing volume") {throw bad("压缩包不完整。请把所有分卷放在同一目录。")}
        if lower.contains("password") || lower.contains("encrypted archive") {throw Failure.password(password.isEmpty ? "请输入压缩包密码。":"密码不正确，或加密数据已损坏。")}
        if lower.contains("no space left") {throw bad("目标磁盘空间不足。")}
        if lower.contains("unsupported method") {throw bad("暂不支持此压缩或加密方式。")}
        let lines=reason.components(separatedBy:.newlines).filter{$0.matches("(?i)error|denied|cannot|failed|unexpected|invalid|sandbox-exec")}
        throw bad("处理失败，请检查文件、分卷和访问权限。\n"+String(lines.prefix(3).joined(separator:"\n").prefix(380)))
    }
    return text
}
