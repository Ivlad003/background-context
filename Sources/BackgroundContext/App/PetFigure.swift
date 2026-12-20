import AppKit
import SwiftUI

/// Draw directly in an AppKit surface so animation never republishes chat state.
struct PetFigure:NSViewRepresentable {
    @ObservedObject var app:Assistant
    let hovered:Bool
    let onHover:(Bool)->Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    func makeNSView(context:Context)->Surface {Surface()}
    func updateNSView(_ view:Surface,context:Context){
        view.app=app
        view.hoverChange=onHover
        view.configure(app.petStyle,app.petMood,hovered,reduce)
    }
    static func dismantleNSView(_ view:Surface,coordinator:()){view.hoverChange=nil;view.stop()}
    final class Surface:NSView {
        weak var app:Assistant?
        var hoverChange:((Bool)->Void)?
        private var hoverArea:NSTrackingArea?
        override func updateTrackingAreas(){
            super.updateTrackingAreas()
            installHoverTracking()
        }
        private func installHoverTracking() {
            if let current=hoverArea,trackingAreas.contains(where:{$0 === current}) {return}
            let area=NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect,.enabledDuringMouseDrag],owner:self,userInfo:nil)
            addTrackingArea(area)
            hoverArea=area
        }
        override func mouseEntered(with event:NSEvent){hoverChange?(true)}
        override func mouseExited(with event:NSEvent){hoverChange?(false)}
        private var style=PetStyle.mint
        private var mood=PetMood.idle
        private var over=false,reduce=false
        private var since=ProcessInfo.processInfo.systemUptime
        private var animation:Task<Void,Never>?
        private var dragOrigin:NSPoint?
        private var initial:NSPoint?
        private var moved=false
        override var mouseDownCanMoveWindow:Bool {false}
        override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
        override func mouseDown(with event:NSEvent){
            dragOrigin=window?.frame.origin
            initial=window?.convertPoint(toScreen:event.locationInWindow);moved=false
        }
        override func mouseDragged(with event:NSEvent){
            guard let initial,let window,let dragOrigin else {return}
            let p=window.convertPoint(toScreen:event.locationInWindow),dx=p.x-initial.x,dy=p.y-initial.y
            guard moved || hypot(dx,dy)>4 else {return}
            moved=true
            window.setFrameOrigin(NSPoint(x:dragOrigin.x+dx,y:dragOrigin.y+dy))
        }
        override func mouseUp(with event:NSEvent){
            defer {initial=nil;dragOrigin=nil;moved=false}
            guard initial != nil else {return}
            if moved {app?.resize?()}
            else if bounds.contains(convert(event.locationInWindow,from:nil)) {app?.openChat?()}
        }
        override func viewDidMoveToWindow(){
            super.viewDidMoveToWindow()
            if window==nil {stop()} else {installHoverTracking();schedule()}
        }
        func configure(_ newStyle:PetStyle,_ newMood:PetMood,_ hover:Bool,_ still:Bool){
            let changed=style != newStyle || mood != newMood || over != hover || reduce != still
            if changed {
                since=app?.signal.previewTime ?? ProcessInfo.processInfo.systemUptime
                style=newStyle;mood=newMood;over=hover;reduce=still
                stop()
            }
            schedule();needsDisplay=true
        }
        func stop(){animation?.cancel();animation=nil}
        func schedule(){
            guard animation==nil,window != nil,!reduce,app?.signal.previewTime==nil else {return}
            animation=Task { [weak self] in
                while !Task.isCancelled {
                    guard let delay=self?.tick() else {return}
                    do {try await Task.sleep(for:.milliseconds(delay))} catch {return}
                }
            }
        }
        private func tick()->Int {
            guard window?.occlusionState.contains(.visible)==true,!isHiddenOrHasHiddenAncestor else {return 850}
            needsDisplay=true
            return mood == .idle || mood == .paused ? (over ? 60 : 130) : 48
        }
        override func draw(_ dirtyRect:NSRect){
            guard let ctx=NSGraphicsContext.current?.cgContext,let app else {return}
            let clock=app.signal.previewTime ?? ProcessInfo.processInfo.systemUptime
            let age=reduce ? 0 : max(0,clock-since)
            let state:PetMood=mood == .idle && !over && age>10 ? .sleeping : mood
            let t=reduce ? 0 : clock
            let level=reduce || ![.speaking,.listening].contains(state) ? 0 : min(1,max(0,app.signal.power))
            ctx.saveGState()
            defer {ctx.restoreGState()}
            let side=min(bounds.width,bounds.height)
            ctx.scaleBy(x:side/200,y:side/200)
            if style == .custom,let art=app.petAtlas {
                let clip=state.sprite
                let column=Int(age*(clip.row==0 ? 1.1 : 7.5))%clip.count
                if let image=art.frame(row:clip.row,column:column){
                    let h=186+level*9
                    ctx.interpolationQuality = .high
                    ctx.draw(image,in:CGRect(x:100-h*6/13,y:4,width:h*12/13,height:h))
                }
            } else if style == .orb {
                ctx.setFillColor(CGColor(red:0.025,green:0.09,blue:0.14,alpha:0.94))
                ctx.fillEllipse(in:CGRect(x:7,y:7,width:186,height:186))
                ParticleOrb.Surface.render(ctx,size:CGSize(width:200,height:200),time:t,power:level,phase:state.phase,small:false)
            } else {
                Kitten(c:ctx,warm:style == .sun).draw(mood:state,time:t,level:level,age:age,hovered:over)
            }
        }
    }
}

/// Original floating cat. All coordinates are in a 200-point square with the origin at the bottom.
private struct Kitten {
    let c:CGContext
    let warm:Bool
    var edge:Int {0x103144}
    var light:Int {warm ? 0xffefd0 : 0xdbfff4}
    var mid:Int {warm ? 0xffb767 : 0x65efcd}
    var low:Int {warm ? 0xdc6648 : 0x16afab}
    var shade:Int {warm ? 0x963d4b : 0x137288}
    func color(_ hex:Int,_ opacity:Double=1)->CGColor {
        CGColor(red:Double(hex>>16)/255,green:Double((hex>>8)&255)/255,blue:Double(hex&255)/255,alpha:opacity)
    }
    func oval(_ x:Double,_ y:Double,_ w:Double,_ h:Double)->CGPath {
        CGPath(ellipseIn:CGRect(x:x-w/2,y:y-h/2,width:w,height:h),transform:nil)
    }
    func dot(_ x:Double,_ y:Double,_ w:Double,_ h:Double,_ hex:Int,_ alpha:Double=1){
        c.addPath(oval(x,y,w,h));c.setFillColor(color(hex,alpha));c.fillPath()
    }
    func path(_ x:Double,_ y:Double,_ segments:[[Double]])->CGPath {
        let p=CGMutablePath();p.move(to:CGPoint(x:x,y:y))
        for v in segments {
            if v.count==2 {p.addLine(to:CGPoint(x:v[0],y:v[1]))}
            else {p.addCurve(to:CGPoint(x:v[4],y:v[5]),control1:CGPoint(x:v[0],y:v[1]),control2:CGPoint(x:v[2],y:v[3]))}
        }
        return p
    }
    func fill(_ p:CGPath,_ colors:[Int],_ width:Double=0,_ border:Int=0x103144){
        let b=p.boundingBoxOfPath
        c.saveGState()
        c.addPath(p);c.clip()
        if let g=CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:colors.map{color($0)} as CFArray,locations:nil){
            c.drawLinearGradient(g,start:CGPoint(x:b.midX-b.width*0.15,y:b.maxY),end:CGPoint(x:b.midX+b.width*0.15,y:b.minY),options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        }
        c.restoreGState()
        if width>0 {stroke(p,border,width)}
    }
    func stroke(_ p:CGPath,_ hex:Int,_ width:Double,_ alpha:Double=1){
        c.addPath(p);c.setStrokeColor(color(hex,alpha));c.setLineWidth(width);c.strokePath()
    }
    func star(_ x:Double,_ y:Double,_ scale:Double,_ tint:Int){
        c.saveGState();c.translateBy(x:x,y:y);c.scaleBy(x:scale,y:scale)
        fill(path(0,13,[[2,3,3,2,11,0],[3,-2,2,-3,0,-13],[-2,-3,-3,-2,-11,0],[-3,2,-2,3,0,13]]),[0xfffce8,tint],1.5)
        c.restoreGState()
    }
    func draw(mood:PetMood,time t:Double,level:Double,age:Double,hovered:Bool){
        let asleep=mood == .sleeping || mood == .paused
        let thinking=mood == .thinking || mood == .starting
        let alert=mood == .answer || mood == .problem
        let ears=mood == .listening
        let speaking=mood == .speaking
        let breath=sin(t*(asleep ? 1.65 : 2.75))
        let jump=alert ? 14*max(0,sin(age*7))*exp(-age*1.7) : 0
        let lift=breath*2.8 + level*6.0 + jump + (hovered ? 3 : 0)
        let look=thinking ? 3.5*sin(3*t) : 1.5*sin(t*1.23)
        c.setLineCap(.round);c.setLineJoin(.round)
        dot(99,8,95-lift,11,0x051626,0.18)
        dot(99,8,69-lift,7,0x03111b,0.27)
        c.translateBy(x:0,y:lift)
        // The tail waves independently of the head.
        let tip=62+10*sin(t*2.1)+level*9
        let tail=path(121,39,[[152,20,181,28,177,tip]])
        stroke(tail,edge,22);stroke(tail,shade,16)
        stroke(path(129,41,[[159,24,176,33,175,tip]]),mid,9)
        fill(oval(177,tip,20,23),[light,mid],2.8)
        for x in [76.0,124.0] {
            fill(oval(x,29,29,21),[low,shade],3)
        }
        fill(oval(100,56,97,71),[shade,mid,low],3.2)
        fill(oval(100,49,60,48),[mid,light],1.5,low)
        // A folded bandana and a bright clasp.
        fill(path(57,78,[[80,68,121,68,143,78],[132,56,105,54,100,46],[94,53,70,56,57,78]]),
             warm ? [0x48ecde,0x1683a8] : [0xffb082,0xf36264],2.4)
        fill(oval(100,57,13,13),[0xfff4ae,0xffb244],1.8)
        dot(98,59,4,4,0xffffff)
        for sign in [-1.0,1.0] {
            c.saveGState();c.translateBy(x:100,y:0);c.scaleBy(x:sign,y:1)
            let up=sign<0 && alert ? 12+6*sin(t*8) : 0
            fill(oval(42+up*0.5,56+up,26,31),[light,mid,low],2.8)
            stroke(path(40,45+up,[[40,49+up]]),shade,2)
            c.restoreGState()
        }
        c.saveGState()
        c.translateBy(x:100,y:104+breath+(asleep ? -6 : 0))
        c.rotate(by:asleep ? -0.10 : thinking ? sin(t*2.2)*0.084 : hovered ? 0.09 : sin(t*1.6)*0.026)
        c.translateBy(x:-100,y:-104)
        for sign in [-1.0,1.0] {
            c.saveGState();c.translateBy(x:100,y:0);c.scaleBy(x:sign,y:1)
            c.translateBy(x:46,y:140)
            c.rotate(by:asleep ? -0.32 : ears ? 0.09+level*0.14 : -0.09+0.045*sin(t*2.8+sign))
            fill(path(-31,10,[[-18,22,4,39,13,37],[22,35,26,6,16,-17],[-31,10]]),[light,mid,low],3.3)
            fill(path(-12,10,[[-2,19,8,28,10,26],[14,22,14,10,12,-2],[-12,10]]),[0xffc1b3,0xff748b],2.2,shade)
            c.restoreGState()
        }
        let head=path(100,162,[[143,162,167,146,169,111],[172,78,147,65,100,65],[53,65,28,78,31,111],[33,146,57,162,100,162]])
        fill(head,[light,mid,mid,low],3.4)
        stroke(path(52,144,[[64,155,89,158,102,157]]),0xffffff,3,0.74)
        for k in -1...1 {
            let x=100+Double(k)*10
            stroke(path(x,155,[[x,Double(k==0 ? 146 : 150)]]),shade,4,0.48)
        }
        let glass=path(100,141,[[136,141,155,134,155,110],[155,86,138,78,100,78],[62,78,45,86,45,110],[45,134,64,141,100,141]])
        stroke(glass,light,6.3)
        fill(glass,[0x295064,0x10273c,0x0c1b2b],3.4,shade)
        stroke(path(56,125,[[63,134,79,134,89,135]]),0xb2ffff,2.4,0.23)
        let blink=t.truncatingRemainder(dividingBy:4.3)
        let open=asleep ? 0 : min(1,abs(blink-3.84)*10)
        for sign in [-1.0,1.0] {
            let x=100+sign*28+look
            let y=111.0+(thinking ? 4 : 0)
            if open<0.2 || (alert && age<0.6 && age>0) {
                let arc=asleep ? -7.0 : 10.0
                stroke(path(x-9,y,[[x-5,y+arc,x+5,y+arc,x+9,y]]),mid,4.6)
            } else {
                c.saveGState()
                c.setShadow(offset:.zero,blur:7,color:color(mid,0.55))
                fill(oval(x,y,15+level*2,open*(23+level*3)),[0xfaffff,mid])
                c.restoreGState()
                dot(x-2.5,y+5*open,5,5*open,0xffffff)
            }
            dot(x+sign*6,96,12,5,0xff8da6,0.91)
            for n in 0...1 {
                let k=Double(n)
                stroke(path(100+sign*59,103-k*7,[[100+sign*78,106-k*13]]),edge,2.7)
                stroke(path(100+sign*59,104-k*7,[[100+sign*78,107-k*13]]),light,1.6)
            }
        }
        if speaking {
            fill(oval(100,98,14,5+14*level),[0xff7392,0xffbda9],1.6)
        } else if mood == .problem {
            stroke(path(94,94,[[97,100,103,100,106,94]]),light,3)
        } else {
            stroke(path(90,99,[[92,94,99,94,100,100],[101,94,108,94,110,99]]),light,3)
        }
        c.restoreGState()
        if thinking {
            for i in 0..<3 {
                let theta=t*2.9+Double(i)*2.094
                fill(oval(100+37*cos(theta),178+7*sin(theta),11,11),[0xf7ebff,0x978cff],2)
            }
        } else if asleep {
            for i in 0...1 {
                let d=Double(i)*0.42+0.75,x=29.0-12*Double(i),y=148.0+23*Double(i)+breath*3
                let z=path(x,y,[[x+12*d,y],[x,y-12*d],[x+12*d,y-12*d]])
                stroke(z,edge,6);stroke(z,light,3)
            }
        } else if alert || hovered {
            star(23,140,0.85+breath*0.12,0xffce57)
            star(172,155,0.68-breath*0.18,0xffce57)
            star(183,132,0.44,mid)
        } else if ears || speaking {
            for s in [-1.0,1.0] {
                for n in 0..<3 {
                    let x=100+s*(78+7*Double(n)),h=4.0+(0.2+level)*Double(n==1 ? 25 : 14)
                    stroke(path(x,119-h/2,[[x,119+h/2]]),edge,6.6)
                    stroke(path(x,119-h/2,[[x,119+h/2]]),mid,3.6)
                }
            }
        }
    }
}
