import AppKit
let folder = URL(fileURLWithPath:CommandLine.arguments[1])
for point in [16,32,128,256,512] {
    for scale in [1,2] {
        let size = point * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:size,pixelsHigh:size,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)
        let factor = CGFloat(size)/1024
        NSGraphicsContext.current?.cgContext.scaleBy(x:factor,y:factor)
        let bounds = NSRect(x:86,y:86,width:852,height:852)
        let shape = NSBezierPath(roundedRect:bounds,xRadius:193,yRadius:193)
        let gradient = NSGradient(starting:NSColor(srgbRed:0.01,green:0.23,blue:0.27,alpha:1),ending:NSColor(srgbRed:0.12,green:0.75,blue:0.64,alpha:1))!
        gradient.draw(in:shape,angle:55)
        for (index,h) in [123,295,494,242,370,137].enumerated() {
            NSColor.white.setFill()
            NSBezierPath(roundedRect:NSRect(x:213+index*107,y:512-h/2,width:64,height:h),xRadius:32,yRadius:32).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let filename = "icon_\(point)x\(point)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using:.png,properties:[:])!.write(to:folder.appending(path:filename))
    }
}
