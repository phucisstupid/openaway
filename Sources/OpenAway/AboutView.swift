import AppKit
import SwiftUI

struct AboutView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 78, height: 78)
                .accessibilityHidden(true)

            VStack(spacing: 5) {
                Text("OpenAway").font(.system(size: 32, weight: .medium, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                Text(version).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }

            Text("An independent break reminder for macOS.")
                .foregroundStyle(.secondary)

            Link(destination: URL(string: "https://github.com/phucisstupid/openaway")!) {
                HStack(spacing: 5) {
                    Text("View on GitHub")
                    Image(systemName: "arrow.up.right").font(.caption.weight(.semibold))
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            .help("phucisstupid/openaway")

            Text("MIT License")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var version: String {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            return "Development build"
        }
        return "Version \(version)"
    }
}
