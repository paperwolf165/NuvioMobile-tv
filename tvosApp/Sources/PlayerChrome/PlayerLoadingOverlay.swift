import SwiftUI

/// Android `LoadingOverlay`: the title's backdrop under a darkening scrim
/// with the logo (or the title) pulsing in the centre until the first frame
/// renders, instead of a black screen.
struct PlayerLoadingOverlay: View {
    let backdropURL: String?
    let logoURL: String?
    let title: String

    @State private var backdrop: UIImage?
    @State private var logo: UIImage?
    @State private var logoFailed = false
    @State private var appeared = false
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.black
            if let backdrop {
                Image(uiImage: backdrop)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .clipped()
                    .transition(.opacity)
            }
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.30), location: 0),
                    .init(color: .black.opacity(0.60), location: 0.35),
                    .init(color: .black.opacity(0.80), location: 0.7),
                    .init(color: .black.opacity(0.90), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            centrePiece
                .opacity(appeared ? 1 : 0)
                .scaleEffect(pulse ? 1.04 : 1)
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading \(title)")
        .task(id: backdropURL) {
            guard let url = backdropURL.flatMap(URL.init(string:)) else { return }
            let image = await ArtworkLoader.shared.image(for: url)
            withAnimation(.easeOut(duration: 0.3)) { backdrop = image }
        }
        .task(id: logoURL) {
            guard let url = logoURL.flatMap(URL.init(string:)) else {
                logoFailed = true
                return
            }
            logo = await ArtworkLoader.shared.image(for: url)
            logoFailed = logo == nil
        }
        .onAppear {
            withAnimation(.linear(duration: 0.7).delay(0.4)) { appeared = true }
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 2).repeatForever(autoreverses: true)) { pulse = true }
        }
    }

    @ViewBuilder
    private var centrePiece: some View {
        if let logo {
            Image(uiImage: logo)
                .resizable()
                .scaledToFit()
                .frame(width: 640, height: 360)
        } else if logoFailed, !title.isEmpty {
            Text(title.tvSafe)
                .font(.system(size: 56, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 96)
        } else {
            ProgressView()
                .controlSize(.large)
                .tint(.white)
        }
    }
}
