import AppKit
import SwiftUI

struct AboutView: View {
    var body: some View {
        VStack {
            Image(nsImage: AppIconImage.current)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 78, height: 78)
                .accessibilityHidden(true)

            VStack {
                Text("Wink").font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(version).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }

            Text("An independent eye break reminder for macOS.")
                .foregroundStyle(.secondary)

            Link("Wink on GitHub", destination: URL(string: "https://github.com/phucisstupid/openaway")!)
        }
        .multilineTextAlignment(.center)
        .scenePadding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var version: String {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            return "Development build"
        }
        return "Version \(version)"
    }
}
