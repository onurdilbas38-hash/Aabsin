import SwiftUI
import UIKit

/// Auswahl des App-Icons. Die eigenen Icons kommen verschlüsselt ins Repo und werden erst
/// beim Bauen entpackt; ihre Namen stehen dann in der Info.plist unter „AabsinAltIcons“.
struct AppIconPicker: View {
    @State private var current: String? = UIApplication.shared.alternateIconName
    @State private var failed = false

    /// z. B. ["AppIcon-1", "AppIcon-2"]
    static var names: [String] {
        let raw = Bundle.main.object(forInfoDictionaryKey: "AabsinAltIcons") as? String ?? ""
        return raw.split(separator: " ").map(String.init).filter { !$0.isEmpty }
    }

    static func title(_ name: String?) -> String {
        guard let name else { return "Standard" }
        return "Icon " + name.replacingOccurrences(of: "AppIcon-", with: "")
    }

    static func preview(_ name: String?) -> String {
        guard let name else { return "IconPreview-Standard" }
        return name.replacingOccurrences(of: "AppIcon-", with: "IconPreview-")
    }

    var body: some View {
        let choices: [String?] = [nil] + Self.names.map { Optional($0) }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 14)], spacing: 14) {
            ForEach(choices, id: \.self) { name in
                Button { choose(name) } label: {
                    VStack(spacing: 6) {
                        Image(Self.preview(name))
                            .resizable()
                            .scaledToFill()
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(current == name ? Color.accentColor : .clear, lineWidth: 3)
                                    .padding(-4)
                            }
                        Text(Self.title(name))
                            .font(.caption)
                            .foregroundStyle(current == name ? .primary : .secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Self.title(name))
                .accessibilityAddTraits(current == name ? .isSelected : [])
            }
        }
        .padding(.vertical, 6)
        .alert("Icon konnte nicht geändert werden", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        }
    }

    private func choose(_ name: String?) {
        guard name != current else { return }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(name)
                current = name
            } catch {
                failed = true
            }
        }
    }
}
