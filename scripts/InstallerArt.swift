import SwiftUI

// The two icons, labels and drag interaction are provided by Finder.
private struct InstallerArt: View {
    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                BrandBackdrop(artWidth: 258)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        AgentMark().fill(mint).frame(width: 30, height: 27)
                        Text("AgentPulse").font(.system(size: 27, weight: .semibold)).tracking(-1)
                    }
                    Text("Drag AgentPulse to Applications.").font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.86))
                }.foregroundStyle(.white).padding(.leading, 36)
            }.frame(height: 124).clipped()
            ZStack {
                LinearGradient(colors: [.white, Color(red: 0.92, green: 0.96, blue: 0.97)],
                               startPoint: .top, endPoint: .bottom)
                Image(systemName: "arrow.right").font(.system(size: 32, weight: .medium))
                    .foregroundStyle(Color(red: 0.03, green: 0.47, blue: 0.41)).offset(y: -20)
                Text("Open it from Applications, then look for the logo in your menu bar.")
                    .font(.system(size: 13)).foregroundStyle(Color(red: 0.26, green: 0.32, blue: 0.37))
                    .offset(y: 80)
            }
        }.frame(width: 600, height: 360)
    }
}

@main struct RenderInstaller {
    @MainActor static func main() throws {
        let destination = URL(fileURLWithPath: CommandLine.arguments[1])
        for scale in [1, 2] {
            let renderer = ImageRenderer(content: InstallerArt())
            renderer.scale = CGFloat(scale)
            guard let cg = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
            let bitmap = NSBitmapImageRep(cgImage: cg)
            bitmap.size = NSSize(width: 600, height: 360)
            let file = scale == 1 ? "installer.png" : "installer@2x.png"
            try bitmap.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(file))
        }
    }
}
