import SwiftUI

/// The CMF Watch Pro 2 render fmc.tools frames dials with (fmc_frontend watch-case.svelte), `content` on its glass.
/// Laid out as the bezel alone (`side` across): the case and strap hang outside it and take no space. The render is
/// square, the bezel 51.75% of it, centred a hair under the middle; the panel 94% of the bezel.
struct WatchFrame<Content: View>: View {
    var side: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        let render = side / 0.5175
        content
            .frame(width: side * 0.94, height: side * 0.94)
            .clipShape(.circle)
            .frame(width: side, height: side)
            .background(Circle().fill(.black))
            .background {
                Image("WatchFrame").resizable().frame(width: render, height: render)
                    .offset(y: -render * 0.00175)
                    .allowsHitTesting(false)
            }
            .accessibilityHidden(true)
    }
}

