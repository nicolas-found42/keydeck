import AppKit
import KeyDeckCore
import SwiftUI

struct ProviderTheme {
    let primary: Color
    let secondary: Color
    let badgeFill: Color

    var gradient: LinearGradient {
        LinearGradient(
            colors: [primary, secondary],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    static func forKind(_ kind: ProviderKind) -> ProviderTheme {
        switch kind {
        case .opencodeGo:
            // Electric Indigo / Violet
            return ProviderTheme(
                primary: Color(red: 0.49, green: 0.23, blue: 0.93),
                secondary: Color(red: 0.65, green: 0.55, blue: 0.98),
                badgeFill: Color(red: 0.95, green: 0.94, blue: 1.0)
            )
        case .openRouter:
            // OpenRouter Signature Indigo-Purple
            return ProviderTheme(
                primary: Color(red: 0.39, green: 0.40, blue: 0.95),
                secondary: Color(red: 0.55, green: 0.36, blue: 0.96),
                badgeFill: Color(red: 0.94, green: 0.94, blue: 1.0)
            )
        case .zai:
            // Z.ai Royal Cobalt / Cyan
            return ProviderTheme(
                primary: Color(red: 0.15, green: 0.39, blue: 0.92),
                secondary: Color(red: 0.22, green: 0.74, blue: 0.97),
                badgeFill: Color(red: 0.92, green: 0.96, blue: 1.0)
            )
        case .mistral:
            // Mistral Sunset Orange / Gold
            return ProviderTheme(
                primary: Color(red: 0.98, green: 0.45, blue: 0.09),
                secondary: Color(red: 0.98, green: 0.80, blue: 0.08),
                badgeFill: Color(red: 1.0, green: 0.96, blue: 0.90)
            )
        case .minimax:
            // MiniMax Coral Rose / Magenta
            return ProviderTheme(
                primary: Color(red: 0.96, green: 0.25, blue: 0.37),
                secondary: Color(red: 0.98, green: 0.44, blue: 0.52),
                badgeFill: Color(red: 1.0, green: 0.93, blue: 0.95)
            )
        case .firecrawl:
            // Firecrawl Ember Orange
            return ProviderTheme(
                primary: Color(red: 0.92, green: 0.35, blue: 0.05),
                secondary: Color(red: 0.98, green: 0.57, blue: 0.24),
                badgeFill: Color(red: 1.0, green: 0.95, blue: 0.91)
            )
        case .ollamaCloud:
            // Ollama Crisp Monochrome / Ice Slate
            return ProviderTheme(
                primary: Color(red: 0.64, green: 0.72, blue: 0.82),
                secondary: Color(red: 0.89, green: 0.92, blue: 0.96),
                badgeFill: Color.white
            )
        case .groq:
            // Groq Blaze Red-Orange
            return ProviderTheme(
                primary: Color(red: 0.96, green: 0.31, blue: 0.21),
                secondary: Color(red: 1.0, green: 0.48, blue: 0.35),
                badgeFill: Color(red: 1.0, green: 0.94, blue: 0.92)
            )
        case .metaMuse:
            // Meta Electric Blue
            return ProviderTheme(
                primary: Color(red: 0.02, green: 0.41, blue: 0.88),
                secondary: Color(red: 0.22, green: 0.74, blue: 0.97),
                badgeFill: Color(red: 0.92, green: 0.96, blue: 1.0)
            )
        case .tinyFish, .keenable:
            return ProviderTheme(
                primary: .accentColor,
                secondary: .accentColor.opacity(0.65),
                badgeFill: .accentColor.opacity(0.12)
            )
        case .custom:
            return ProviderTheme(
                primary: Color(red: 0.08, green: 0.72, blue: 0.65),
                secondary: Color(red: 0.20, green: 0.83, blue: 0.60),
                badgeFill: Color(red: 0.92, green: 0.99, blue: 0.97)
            )
        }
    }
}

struct ProviderLogoView: View {
    let provider: ProviderConfig
    var size: CGFloat = 18

    private var theme: ProviderTheme { ProviderTheme.forKind(provider.kind) }

    var body: some View {
        let radius = size * 0.26
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(theme.badgeFill.opacity(0.95))
            if let nsImage = logoImage {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(size * 0.12)
            } else {
                Image(systemName: provider.kind.symbolName)
                    .font(.system(size: size * 0.56, weight: .semibold))
                    .foregroundStyle(theme.primary)
            }
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(theme.primary.opacity(0.45), lineWidth: 1)
        )
        .shadow(color: theme.primary.opacity(0.18), radius: 2, y: 1)
    }

    private var logoImage: NSImage? {
        let resourceName: String
        if provider.kind == .custom {
            guard provider.primaryEnvVar == "HF_TOKEN" else { return nil }
            resourceName = "hugging-face"
        } else {
            resourceName = provider.kind.rawValue
        }
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "png", subdirectory: "Logos") else {
            return nil
        }
        return NSImage(contentsOf: url)
    }
}

/// Cash-themed dollar meter for unlimited OpenRouter balances (no misleading percentage).
struct MoneyBalanceBar: View {
    let balanceDollars: Double
    var compact: Bool = false

    private var tierCap: Double {
        if balanceDollars <= 10 { return 10 }
        if balanceDollars <= 25 { return 25 }
        if balanceDollars <= 50 { return 50 }
        if balanceDollars <= 100 { return 100 }
        if balanceDollars <= 250 { return 250 }
        if balanceDollars <= 500 { return 500 }
        return max(1000, ceil(balanceDollars / 500) * 500)
    }

    private var fillFraction: Double {
        guard tierCap > 0 else { return 0 }
        return max(0.03, min(1.0, balanceDollars / tierCap))
    }

    private var isLow: Bool { balanceDollars < 2.0 }

    private var billGradient: LinearGradient {
        if isLow {
            return LinearGradient(
                colors: [Color(red: 0.90, green: 0.28, blue: 0.22), Color(red: 0.96, green: 0.62, blue: 0.04)],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        return LinearGradient(
            colors: [
                Color(red: 0.06, green: 0.58, blue: 0.36), // rich dollar-bill emerald
                Color(red: 0.16, green: 0.78, blue: 0.48), // bright mint green
                Color(red: 0.95, green: 0.76, blue: 0.22), // gold coin highlight
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "banknote.fill")
                        .font(compact ? .caption2 : .caption)
                        .foregroundStyle(isLow ? Color.orange : Color(red: 0.16, green: 0.78, blue: 0.48))
                    Text("Cash Balance")
                        .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
                }
                Spacer()
                Text(String(format: "$%.2f", balanceDollars))
                    .font(compact ? .caption.weight(.bold).monospacedDigit() : .subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(isLow ? Color.orange : Color(red: 0.22, green: 0.85, blue: 0.54))
                Text("/ $\(Int(tierCap)) tier")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: compact ? 4 : 6, style: .continuous)
                        .fill(Color(red: 0.08, green: 0.22, blue: 0.14).opacity(0.55))

                    RoundedRectangle(cornerRadius: compact ? 4 : 6, style: .continuous)
                        .fill(billGradient)
                        .frame(width: max(8, geo.size.width * fillFraction))

                    // Subtle cash-bill notch ticks (25%, 50%, 75%)
                    HStack(spacing: 0) {
                        Spacer()
                        Rectangle().fill(Color.black.opacity(0.22)).frame(width: 1)
                        Spacer()
                        Rectangle().fill(Color.black.opacity(0.22)).frame(width: 1)
                        Spacer()
                        Rectangle().fill(Color.black.opacity(0.22)).frame(width: 1)
                        Spacer()
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: compact ? 4 : 6, style: .continuous)
                        .strokeBorder(Color(red: 0.20, green: 0.72, blue: 0.45).opacity(0.35), lineWidth: 0.75)
                )
            }
            .frame(height: compact ? 8 : 11)
        }
    }
}
