import Foundation
import CoreFoundation
import zlib

private extension Data {
    mutating func u16(_ i:Int) {var n=UInt16(truncatingIfNeeded:i).littleEndian; Swift.withUnsafeBytes(of:&n){append(contentsOf:$0)}}
    mutating func u32(_ i:Int) {var n=UInt32(truncatingIfNeeded:i).littleEndian; Swift.withUnsafeBytes(of:&n){append(contentsOf:$0)}}
    mutating func u64(_ i:Int) {var n=UInt64(i).littleEndian; Swift.withUnsafeBytes(of:&n){append(contentsOf:$0)}}
    func n16(_ i:Int)->Int { Int(self[i]) + Int(self[i+1])*256 }
    func n32(_ i:Int)->Int { n16(i) + n16(i+2)*65536 }
    mutating func put16(_ i:Int,_ n:Int){self[i]=UInt8(truncatingIfNeeded:n);self[i+1]=UInt8(truncatingIfNeeded:n>>8)}
    mutating func put32(_ i:Int,_ n:Int){put16(i,n);put16(i+2,n>>16)}
}
private let max32=0xffffffff
private func endZIP(_ f:FileHandle,_ count:Int,_ size:Int,_ off:Int)throws {
    var data=Data()
    if count>=65535 || off>=max32 || size>=max32 {
        data.u32(0x06064b50);data.u64(44);data.u16(45);data.u16(45)
        data.u32(0);data.u32(0);data.u64(count);data.u64(count);data.u64(size);data.u64(off)
        data.u32(0x07064b50);data.u32(0);data.u64(off+size);data.u32(1)
    }
    data.u32(0x06054b50);data.u32(0)
    data.u16(min(count,65535));data.u16(min(count,65535))
    data.u32(min(size,max32));data.u32(min(off,max32));data.u16(0)
    try f.write(contentsOf:data)
}
// Plain Windows ZIP uses DOS attributes and raw DEFLATE. ZIP64 is only used when needed.
final class CleanZIP {
    let output:FileHandle
    var index=Data(),count=0
    init(_ path:URL)throws {output=try outputFile(path)}
    func write(_ folder:URL)throws {
        guard try status(folder).folder,folder.path != "/" else {throw bad("请选择普通文件夹。")}
        try add(Item(path:folder,st:try status(folder),name:windows(folder.lastPathComponent)),"")
        let pos=Int(try output.offset())
        try output.write(contentsOf:index)
        try endZIP(output,count,index.count,pos)
        try output.close()
    }
    func add(_ item:Item,_ prefix:String)throws {
        try check()
        let dir=item.st.folder
        let path=prefix+item.name+(dir ? "/" : "")
        let name=Data(path.utf8)
        guard name.count<=65535 else {throw bad("文件路径过长。")}
        let pos=Int(try output.offset()), size=dir ? 0:Int(item.st.st_size)
        let large=size>=0xff000000
        var dt=tm(),ts=item.st.st_mtimespec.tv_sec
        localtime_r(&ts,&dt)
        let time=Int(dt.tm_hour)*2048+Int(dt.tm_min)*32+Int(dt.tm_sec)/2
        let day=(min(max(Int(dt.tm_year),80),207)-80)*512+(Int(dt.tm_mon)+1)*32+Int(dt.tm_mday)
        var crc=0,packed=0
        func header(_ central:Bool)->Data {
            let bigOffset=central && pos>=max32
            var extra=Data(),h=Data()
            if large || bigOffset {
                extra.u16(1);extra.u16((large ? 16 : 0)+(bigOffset ? 8 : 0))
                if large {extra.u64(size);extra.u64(packed)}
                if bigOffset {extra.u64(pos)}
            }
            if central {h.u32(0x02014b50);h.u16(extra.isEmpty ? 20:45)}
            else {h.u32(0x04034b50)}
            h.u16(extra.isEmpty ? 20:45);h.u16(0x800);h.u16(dir ? 0:8)
            h.u16(time);h.u16(day);h.u32(crc)
            h.u32(large ? max32:packed);h.u32(large ? max32:size)
            h.u16(name.count);h.u16(extra.count)
            if central {
                h.u16(0);h.u16(0);h.u16(0);h.u32(dir ? 0x10:0x20)
                h.u32(bigOffset ? max32:pos)
            }
            h.append(name);h.append(extra)
            return h
        }
        try output.write(contentsOf:header(false))
        if !dir {
            let f=try readSource(item.path,item.st)
            defer {try? f.close()}
            let start=try output.offset()
            (crc,packed)=try encode(f,size)
            try verifySource(f,item.st)
            try output.seek(toOffset:UInt64(pos))
            try output.write(contentsOf:header(false))
            try output.seek(toOffset:start+UInt64(packed))
        }
        index.append(header(true));count+=1
        if dir {
            for child in try inputs(contents(item.path),true) {try add(child,path)}
        }
    }
    func encode(_ source:FileHandle,_ size:Int)throws->(Int,Int) {
        var z=z_stream()
        guard deflateInit2_(&z,6,Z_DEFLATED,-15,8,Z_DEFAULT_STRATEGY,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size))==Z_OK else {throw bad("无法启动 ZIP 压缩。")}
        defer {deflateEnd(&z)}
        let capacity=256*1024
        let buf=UnsafeMutablePointer<UInt8>.allocate(capacity:capacity)
        defer {buf.deallocate()}
        var crc:uLong=0
        repeat {
            try check()
            let block=try source.read(upToCount:capacity) ?? Data()
            try block.withUnsafeBytes { bytes in
                z.next_in=UnsafeMutablePointer(mutating:bytes.bindMemory(to:UInt8.self).baseAddress)
                z.avail_in=UInt32(bytes.count)
                if !bytes.isEmpty {crc=crc32(crc,z.next_in,z.avail_in)}
                repeat {
                    z.next_out=buf;z.avail_out=UInt32(capacity)
                    let code=deflate(&z,bytes.isEmpty ? Z_FINISH:Z_NO_FLUSH)
                    guard code==Z_OK || code==Z_STREAM_END else {throw bad("压缩时出错。")}
                    let length=capacity-Int(z.avail_out)
                    if length>0 {try output.write(contentsOf:Data(bytes:buf,count:length))}
                    if code==Z_STREAM_END {break}
                } while z.avail_in>0 || bytes.isEmpty
            }
            if block.isEmpty {break}
        } while true
        guard z.total_in==size else {throw bad("读取文件时大小发生变化。")}
        return (Int(crc),Int(z.total_out))
    }
}

// Rewrite only the filename headers in a private copy of legacy, single-volume ZIPs.
// The compressed data, encryption and CRC stay intact. 7zz performs the actual extraction.
func legacyZIP(_ path:URL,_ temp:URL,_ code:Int)throws->URL {
    guard path.pathExtension.lowercased()=="zip" else {return path}
    let src=try FileHandle(forReadingFrom:path)
    defer {try? src.close()}
    func readAt(_ off:Int,_ len:Int)throws->Data {
        guard off>=0,len>=0 else {throw bad("ZIP 目录无效。")}
        try src.seek(toOffset:UInt64(off))
        let data=try src.read(upToCount:len) ?? Data()
        guard data.count==len else {throw bad("ZIP 文件不完整。")}
        return data
    }
    let total=Int(try src.seekToEnd())
    guard total>=22 else {return path}
    let length=min(total,65557), tail=try readAt(total-length,length)
    guard let i=stride(from:length-22,through:0,by:-1).first(where:{tail.n32($0)==0x06054b50 && $0+22+tail.n16($0+20)==length}),
          tail.n32(i+4)==0 else {return path}
    let offset=tail.n32(i+16),sz=tail.n32(i+12),cnt=tail.n16(i+10)
    guard offset+sz==total-length+i,sz<128*1024*1024,cnt<65535 else {return path}
    let cd=try readAt(offset,sz)
    var entries=[(index:Int,off:Int,raw:Data,old:Bool)](), at=0,stale=false
    for _ in 0..<cnt {
        guard at+46<=sz,cd.n32(at)==0x02014b50 else {return path}
        let n=cd.n16(at+28), end=at+46+n+cd.n16(at+30)+cd.n16(at+32)
        guard end<=sz else {return path}
        let raw=cd.subdata(in:at+46..<at+46+n)
        let old=cd.n16(at+8)&2048==0 && raw.contains(where:{$0>=128})
        if old {stale=true}
        entries.append((at,cd.n32(at+42),raw,old));at=end
    }
    guard stale else {return path}
    let codes=[936,950,932,65001,437].contains(code) ? [code]:[65001,936,437]
    let encodings=codes.map {String.Encoding(rawValue:CFStringConvertEncodingToNSStringEncoding(CFStringConvertWindowsCodepageToEncoding(UInt32($0))))}
    guard let enc=encodings.first(where:{ enc in entries.allSatisfy{!$0.old || String(data:$0.raw,encoding:enc) != nil} }) else {
        throw bad("此编码无法读取所有文件名，请切换其他编码。")
    }
    progress("正在还原旧版 ZIP 文件名")
    let result=temp/"decoded.zip",out=try outputFile(result)
    defer {try? out.close()}
    var central=Data()
    entries.sort{$0.off<$1.off}
    for (k,e) in entries.enumerated() {
        try check()
        let end=k+1<cnt ? entries[k+1].off : offset
        var local=try readAt(e.off,30),h=cd.subdata(in:e.index..<e.index+46)
        let n=local.n16(26),extra=local.n16(28),m=h.n16(30)
        guard local.n32(0)==0x04034b50,n==e.raw.count,try readAt(e.off+30,n)==e.raw else {throw bad("ZIP 文件名记录不一致。")}
        let name=e.old ? Data(String(data:e.raw,encoding:enc)!.nfc.utf8) : e.raw
        let newOff=Int(try out.offset())
        guard name.count<65536,newOff<max32,end<=offset,end>=e.off+30+n+extra else {throw bad("旧版 ZIP 目录异常。")}
        if e.old {local.put16(6,local.n16(6)|2048);h.put16(8,h.n16(8)|2048)}
        local.put16(26,name.count);h.put16(28,name.count);h.put16(32,0);h.put32(42,newOff)
        central.append(h);central.append(name)
        central.append(cd.subdata(in:e.index+46+n..<e.index+46+n+m))
        try out.write(contentsOf:local);try out.write(contentsOf:name)
        var cursor=e.off+30+n
        while cursor<end {
            try check()
            let block=try readAt(cursor,min(1024*1024,end-cursor))
            try out.write(contentsOf:block);cursor+=block.count
        }
    }
    let pos=Int(try out.offset())
    try out.write(contentsOf:central);try endZIP(out,cnt,central.count,pos)
    return result
}
