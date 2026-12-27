import AppKit
let out=URL(fileURLWithPath:CommandLine.arguments[1])
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let n=size*scale
        let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        let context=NSGraphicsContext(bitmapImageRep:rep)!
        NSGraphicsContext.current=context
        context.cgContext.scaleBy(x:CGFloat(n)/1024,y:CGFloat(n)/1024)
        func box(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ r:CGFloat)->NSBezierPath {
            NSBezierPath(roundedRect:NSRect(x:x,y:y,width:w,height:h),xRadius:r,yRadius:r)
        }
        let base=box(94,94,836,836,192)
        let dark=NSColor(srgbRed:0.008,green:0.34,blue:0.35,alpha:1)
        NSGraphicsContext.saveGraphicsState()
        let sh=NSShadow();sh.shadowColor=NSColor.black.withAlphaComponent(0.24);sh.shadowBlurRadius=24;sh.shadowOffset=NSSize(width:0,height:-11);sh.set()
        dark.setFill();base.fill();NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting:NSColor(srgbRed:0.1,green:0.79,blue:0.69,alpha:1),ending:dark)!.draw(in:base,angle:-68)
        let mint=NSColor(srgbRed:0.63,green:0.93,blue:0.83,alpha:1)
        NSGradient(starting:.white,ending:mint)!.draw(in:box(263,254,498,404,68),angle:-90)
        NSColor.white.setFill();box(222,610,580,129,44).fill()
        dark.setFill();box(455,609,114,130,3).fill()
        for i in 0..<4 {
            let left=i%2==0
            NSColor.white.setFill();box(left ? 454:514,CGFloat(699-i*26),56,19,5).fill()
        }
        dark.setFill();box(443,379,138,169,43).fill()
        mint.setFill();box(476,403,72,51,16).fill()
        dark.setFill();box(493,519,38,104,14).fill()
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        try! rep.representation(using:.png,properties:[:])!.write(to:out.appendingPathComponent("icon_\(size)x\(size)"+(scale==1 ? "":"@2x")+".png"))
    }
}
