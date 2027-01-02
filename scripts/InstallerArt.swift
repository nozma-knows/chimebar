import SwiftUI

// Finder draws the two icons and their labels over the middle of this image.
private let canvas = CGSize(width: 580, height: 358)
private let teal = Color(red: 0.01, green: 0.44, blue: 0.38)

private struct InstallerArt: View {
    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                BrandBackdrop(artWidth: 250)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 9) {
                        AgentMark().fill(mint).frame(width: 25, height: 25)
                        Text("Install Chimebar").font(.system(size: 25, weight: .semibold)).tracking(-0.8)
                    }
                    Text("Drag to Applications or double-click Chimebar.")
                        .font(.system(size: 15)).foregroundStyle(.white.opacity(0.9))
                }.foregroundStyle(.white).padding(.leading, 30)
            }.frame(height: 106).clipped()

            // The arrow points from one Finder icon center to the other.
            Image(systemName: "arrow.right")
                .font(.system(size: 30, weight: .medium)).foregroundStyle(teal)
                .frame(width: canvas.width, height: 152)
                .padding(.bottom, 18)
            Rectangle().fill(Color.pulseInk.opacity(0.1)).frame(height: 1).padding(.horizontal, 30)
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Open Chimebar from Applications.")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.pulseInk)
                    Text("Look for the three bars in your menu bar.")
                        .font(.system(size: 13)).foregroundStyle(Color(red: 0.30, green: 0.36, blue: 0.41))
                }
                Spacer()
                HStack(spacing: 13) {
                    AgentMark().fill(mint).frame(width: 17, height: 16)
                    Image(systemName: "wifi")
                    Image(systemName: "battery.100")
                    Image(systemName: "switch.2")
                }
                .font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                .padding(.horizontal, 14).frame(height: 32)
                .background(Color.pulseInk, in: RoundedRectangle(cornerRadius: 9))
            }.padding(.horizontal, 30).padding(.bottom, 6).frame(maxHeight: .infinity)
        }
        .frame(width: canvas.width, height: canvas.height)
        .background(LinearGradient(colors: [.white, Color(red: 0.95, green: 0.97, blue: 0.98)],
                                   startPoint: .top, endPoint: .bottom))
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
            bitmap.size = canvas
            let file = scale == 1 ? "installer.png" : "installer@2x.png"
            try bitmap.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(file))
        }
    }
}
