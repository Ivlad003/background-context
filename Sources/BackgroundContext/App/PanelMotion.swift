import SwiftUI

struct PanelPress:ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration:Configuration)->some View {
        configuration.label
            .opacity(enabled ? (configuration.isPressed ? 0.73 : 1) : 0.47)
            .scaleEffect(reduce || !configuration.isPressed ? 1 : 0.966)
            .animation(reduce ? nil : .easeOut(duration:0.12),value:configuration.isPressed)
            .panelHover(configuration.isPressed ? 0 : 0.035)
    }
}

struct Reveal:ViewModifier {
    @Environment(\.accessibilityReduceMotion) var reduce
    @PanelState var visible=false
    func body(content:Content)->some View {
        content.opacity(visible || reduce ? 1 : 0.45)
            .offset(y:visible || reduce ? 0 : 5)
            .onAppear {
                if reduce {visible=true}
                else {withAnimation(.easeOut(duration:0.19)){visible=true}}
            }
    }
}
extension View {
    func revealPanel()->some View {modifier(Reveal())}
}

enum HoverMotion {
    static func scale(_ over:Bool,reduce:Bool,amount:CGFloat)->CGFloat {
        over && !reduce ? 1+amount : 1
    }
}

private struct PanelHover:ViewModifier {
    let amount:CGFloat
    @Environment(\.accessibilityReduceMotion) var reduce
    @Environment(\.isEnabled) var enabled
    @PanelState private var inside=false
    func body(content:Content)->some View {
        let over=inside && enabled
        let shape=RoundedRectangle(cornerRadius:amount==0 ? 9 : 18,style:.continuous)
        content
            .overlay {
                shape.fill(Color.lagoon.opacity(over ? 0.085 : 0))
                    .overlay(shape.strokeBorder(Color.lagoon.opacity(over ? 0.38 : 0),lineWidth:1))
                    .allowsHitTesting(false)
            }
            .scaleEffect(HoverMotion.scale(over,reduce:reduce,amount:amount))
            .animation(reduce ? nil : .smooth(duration:over ? 0.16 : 0.23),value:over)
            .onHover{inside=$0}
            .onDisappear{inside=false}
    }
}
extension View {
    func panelHover(_ amount:CGFloat=0)->some View {modifier(PanelHover(amount:amount))}
}
