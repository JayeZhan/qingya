import AppKit

// The app carries plist templates, not active copies of the services. Install per user.
enum FinderActions {
    struct Problem:LocalizedError {
        let text:String
        var errorDescription:String? {text}
        init(_ s:String) {text=s}
    }
    static let root=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Services",isDirectory:true)
    static let app=Bundle.main.bundleURL
    static let allowed:Set<String>=["local.finder.windows-compatible-zip","local.qingya.archive.create","local.qingya.archive.extract","local.qingya.archive.list","local.qingya.archive.test"]
    static func data(_ o:Any)throws->Data {
        try PropertyListSerialization.data(fromPropertyList:o,format:.xml,options:0)
    }
    struct Workflow {
        let url:URL, id:String, info:Data, doc:Data
        var meta:URL {url.appendingPathComponent("Contents/Info.plist")}
        var matches:Bool {
            guard (try? url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink)==false else {return false}
            return (try? Data(contentsOf:meta))==info &&
                (try? Data(contentsOf:url.appendingPathComponent("Contents/document.wflow")))==doc
        }
    }
    static func workflows(at directory:URL=root)throws->[Workflow] {
        guard let recipe=Bundle.main.url(forResource:"FinderActions",withExtension:"plist"),
              let items=try PropertyListSerialization.propertyList(from:Data(contentsOf:recipe),format:nil) as? [[String:Any]],items.count==5
        else {throw Problem("找不到完整的右键菜单模板。")}
        var result=[Workflow]()
        let quoted="'"+app.path.replacingOccurrences(of:"'",with:"'\\''")+"'"
        for item in items {
            guard let info=item["info"] as? [String:Any],let title=info["CFBundleName"] as? String,
                let ident=info["CFBundleIdentifier"] as? String,allowed.contains(ident),
                let mode=item["mode"] as? String, var doc=item["doc"] as? [String:Any],
                var actions=doc["actions"] as? [[String:Any]], var action=actions.first?["action"] as? [String:Any],
                var params=action["ActionParameters"] as? [String:Any] else {throw Problem("右键菜单模板不完整。")}
            params["COMMAND_STRING"]="set -eu\n[ \"$#\" -gt 0 ] || exit 0\nexec /usr/bin/open -n "+quoted+" --args --qing "+mode+" \"$@\"\n"
            action["ActionParameters"]=params;actions[0]["action"]=action;doc["actions"]=actions
            let dest=directory.appendingPathComponent(title+".workflow",isDirectory:true)
            result.append(Workflow(url:dest,id:ident,info:try data(info),doc:try data(doc)))
        }
        return result
    }
    static func install(at directory:URL=root)throws->Int {
        let fm=FileManager.default
        if app.path.contains("/AppTranslocation/") || (app.path.hasPrefix("/Volumes/") && (try? app.resourceValues(forKeys:[.volumeIsReadOnlyKey]).volumeIsReadOnly)==true) {
            throw Problem("请先将「轻压」拖入「应用程序」，推出磁盘映像，再从「应用程序」打开轻压。")
        }
        let expected=try workflows(at:directory)
        try fm.createDirectory(at:directory,withIntermediateDirectories:true)
        var todo=[(URL,Data,Data,Bool)]()
        for workflow in expected {
            let dest=workflow.url,meta=workflow.meta,ident=workflow.id
            let exists=fm.fileExists(atPath:dest.path)
            if exists {
                guard (try dest.resourceValues(forKeys:[.isSymbolicLinkKey])).isSymbolicLink==false,
                      let old=try? Data(contentsOf:meta),
                      let oldInfo=try? PropertyListSerialization.propertyList(from:old,format:nil) as? [String:Any],
                      oldInfo["CFBundleIdentifier"] as? String == ident else {
                    throw Problem("同名的其他工作流程已存在，未改动。\n"+dest.path)
                }
                if workflow.matches {continue}
            }
            todo.append((dest,workflow.info,workflow.doc,exists))
        }
        if todo.isEmpty {return 0}
        let temp=directory.appendingPathComponent(".qing-install-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        var done=[(URL,URL,Bool)]()
        do {
            for (dest,info,doc,existed) in todo {
                let new=temp.appendingPathComponent(UUID().uuidString,isDirectory:true)
                let base=new.appendingPathComponent("Contents",isDirectory:true)
                try fm.createDirectory(at:base,withIntermediateDirectories:true)
                try info.write(to:base.appendingPathComponent("Info.plist"))
                try doc.write(to:base.appendingPathComponent("document.wflow"))
                if renamex_np(new.path,dest.path,UInt32(existed ? RENAME_SWAP:RENAME_EXCL)) != 0 {
                    throw Problem("无法安装右键操作。\n"+dest.path)
                }
                done.append((dest,new,existed))
            }
        } catch {
            var restored=true
            for (dst,old,existed) in done.reversed() {
                if renamex_np(dst.path,old.path,UInt32(existed ? RENAME_SWAP:RENAME_EXCL)) != 0 {restored=false}
            }
            if restored {try? fm.removeItem(at:temp)}
            throw error
        }
        try? fm.removeItem(at:temp)
        return done.count
    }
    static func refresh() {
        let p=Process()
        p.executableURL=URL(fileURLWithPath:"/System/Library/CoreServices/pbs")
        p.arguments=["-update"]
        try? p.run()
    }
    static func setup(_ manual:Bool=false) {
        do {
            let count=try install()
            if count>0 || manual {refresh()}
            if manual || count>0 {
                message("已安装 5 项访达快速操作","在访达中右键选择「快速操作」。若有缺少，请打开「自定义…」，勾选四个「轻压」操作和「压缩为 Windows 兼容 ZIP」。")
            }
        }catch {message("未能安装访达快速操作",error.localizedDescription)}
    }
}
