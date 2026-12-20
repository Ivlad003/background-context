import SwiftUI
import AppKit

/// One lightweight AppKit surface. Only the visible moving state schedules refreshes.
struct ParticleOrb:NSViewRepresentable {
    let phase:RoomPhase
    let signal:RoomSignal
    var compact=false
    var hidden=false
    @Environment(\.accessibilityReduceMotion) var reduce
    func makeNSView(context:Context)->Surface { Surface() }
    func updateNSView(_ view:Surface,context:Context) {
        view.phase=phase; view.small=compact; view.signal=signal
        view.still=reduce || hidden
        view.schedule()
        view.needsDisplay=true
    }
    static func dismantleNSView(_ view:Surface,coordinator:()) { view.ticks?.cancel() }
    final class Surface:NSView {
        var phase=RoomPhase.waiting
        var signal:RoomSignal?
        var small=false, still=false
        var ticks:Task<Void,Never>?
        override func hitTest(_ point:NSPoint)->NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); schedule() }
        func schedule() {
            let animate=phase.moving && !still && window != nil && signal?.previewTime==nil
            if !animate { ticks?.cancel();ticks=nil;return }
            guard ticks==nil else {return}
            ticks=Task { [weak self] in
                while !Task.isCancelled {
                    let visible=self?.window?.occlusionState.contains(.visible)==true && self?.isHiddenOrHasHiddenAncestor==false
                    if visible {self?.needsDisplay=true}
                    do {try await Task.sleep(for:.milliseconds(visible ? (self?.small==true ? 60 : 42) : 600))} catch {return}
                }
            }
        }
        override func draw(_ dirtyRect:NSRect) {
            guard let c=NSGraphicsContext.current?.cgContext else {return}
            let time = still || !phase.moving ? 0 : signal?.previewTime ?? ProcessInfo.processInfo.systemUptime
            let power = !still && (phase == .listening || phase == .speaking) ? signal?.power ?? 0 : 0
            Self.render(c,size:bounds.size,time:time,power:power,phase:phase,small:small)
        }

        // Tilted spherical strands, projected in 3D. Depth changes both dot size and light.
        static func render(_ c:CGContext,size:CGSize,time t:Double,power:Double,phase:RoomPhase,small:Bool) {
            let side=min(size.width,size.height)
            guard side>0 else {return}
            let thinking=phase == .thinking || phase == .preparing || phase == .starting
            let speaking=phase == .speaking
            let amp=power
            let radius=side*(small ? 0.337 : 0.358)*(1.0+amp*0.107)
            let motion=t*(thinking ? 1.68 : speaking ? 1.18 : 0.57)
            let tone:(CGFloat,CGFloat,CGFloat)
            switch phase {
            case .starting,.thinking,.preparing: tone=(0.57,0.59,1)
            case .speaking: tone=(0.21,0.87,1)
            case .problem: tone=(1,0.57,0.30)
            case .stopped: tone=(0.47,0.57,0.66)
            default:tone=(0.13,1,0.81)
            }
            c.saveGState()
            defer {c.restoreGState()}
            c.translateBy(x:size.width/2,y:size.height/2)
            let colors=[CGColor(red:tone.0,green:tone.1,blue:tone.2,alpha:0.035),
                        CGColor(red:tone.0,green:tone.1,blue:tone.2,alpha:0.19+0.09*amp),
                        CGColor(red:tone.0,green:tone.1,blue:tone.2,alpha:0)]
            if let gradient=CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:colors as CFArray,locations:[0,0.65,1]) {
                c.drawRadialGradient(gradient,startCenter:.zero,startRadius:0,endCenter:.zero,endRadius:min(side*0.50,radius*1.37),options:[])
            }
            c.setBlendMode(.plusLighter)
            let bands=small ? 8 : 28
            let dots=small ? 22 : 98
            let tilt=0.41+0.17*sin(motion*0.71)
            let ca=cos(tilt),sa=sin(tilt)
            let roll=(thinking ? motion*0.26 : 0.27)+0.09*cos(motion)
            let cr=cos(roll),sr=sin(roll)
            for band in 0..<bands {
                let u=Double(band)/Double(bands-1)
                let lat=(u-0.5)*2.97
                let count=max(7,Int(Double(dots)*cos(lat)))
                let blue=0.98-0.23*u
                let green=0.49+0.5*u
                let white=0.19+0.42*pow(sin(u*Double.pi),6)
                for index in 0..<count {
                    let phi=Double(index)*2*Double.pi/Double(count)+0.24*motion+0.067*Double(band)
                    let swell=sin(3*phi-2*motion+lat*2.6)
                    let wave=sin(2*phi+motion+lat*4.3)
                    let angle=lat+cos(lat)*(0.15*wave+(0.073+amp*0.1)*swell)
                    let r=radius*(1+0.038*wave+(0.045+0.074*amp)*swell)
                    let z=cos(angle)*sin(phi)
                    let x=r*cos(angle)*cos(phi),y=r*(sin(angle)*ca-z*sa)
                    let depth=0.5+0.5*(z*ca+sin(angle)*sa)
                    let px=cr*x-sr*y,py=sr*x+cr*y
                    let gleam=pow(max(0,cos(phi-motion-2.1*u)),7)
                    let d=(small ? 0.40+0.31*depth : 0.29+0.50*depth+0.33*gleam)*min(1.2,side/(small ? 32 : 215))
                    let a=0.12+0.61*depth*depth+0.25*gleam
                    c.setFillColor(red:tone.0*0.68+white*0.32,green:tone.1*0.58+green*0.42,blue:blue*0.53+tone.2*0.47,alpha:a)
                    c.fillEllipse(in:CGRect(x:px-d,y:py-d,width:2*d,height:2*d))
                }
            }
            // Twin luminous filaments move around the volume and respond to the microphone envelope.
            for ring in 0..<3 {
                let k=Double(ring)
                let n=small ? 49 : 212
                for i in 0..<n {
                    let theta=Double(i)*2*Double.pi/Double(n)+motion*0.73
                    let r=radius*(1.02+0.032*k+0.05*sin(theta*3-motion+k*0.37))
                    let twist=0.38-0.48*k+0.25*sin(motion*0.8+k)
                    let x=r*cos(theta)
                    let y=r*(sin(theta)*(0.25+k*0.23)+sin(3*theta-2*motion+k)*(0.08+0.12*amp))
                    let px=x*cos(twist)-y*sin(twist),py=x*sin(twist)+y*cos(twist)
                    let beam=pow(max(0,cos(theta-motion*1.72+k*2.2)),5)
                    let a=0.26+beam*0.65+0.09*sin(theta)
                    let d=(small ? 0.43 : 0.56)+beam*(small ? 0.24 : 0.75)
                    if beam>0.3 && !small {
                        c.setFillColor(red:tone.0,green:tone.1,blue:tone.2,alpha:beam*0.086)
                        c.fillEllipse(in:CGRect(x:px-4*d,y:py-4*d,width:8*d,height:8*d))
                    }
                    c.setFillColor(red:tone.0+beam*(1-tone.0),green:tone.1,blue:tone.2,alpha:a)
                    c.fillEllipse(in:CGRect(x:px-d,y:py-d,width:2*d,height:2*d))
                }
            }
        }
    }
}
