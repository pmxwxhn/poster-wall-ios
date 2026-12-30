import SwiftUI
import UIKit

/// 单图灯箱：左右分页浏览，支持双击与捏合缩放
struct ShotViewer: View {
    @Environment(\.dismiss) private var dismiss
    let images: [UIImage]
    let title: String
    @State private var index: Int

    init(images: [UIImage], title: String, startIndex: Int = 0) {
        self.images = images
        self.title = title
        _index = State(initialValue: startIndex)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if images.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary)
                    Text("图片加载失败").font(.subheadline).foregroundStyle(.secondary)
                }
            } else {
                TabView(selection: $index) {
                    ForEach(Array(images.enumerated()), id: \.offset) { idx, img in
                        ZoomableImage(image: img)
                            .tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()
            }
            topBar
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(false)
    }

    private var topBar: some View {
        VStack {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                }
                Spacer()
                Text("\(index + 1) / \(images.count)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                Spacer()
                Color.clear.frame(width: 36, height: 36)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            Spacer()
            Text(title)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.8))
                .padding(.bottom, 14)
        }
        .allowsHitTesting(true)
    }
}

struct ZoomableImage: View {
    let image: UIImage
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .scaleEffect(scale)
            .gesture(
                MagnifyGesture()
                    .onChanged { value in
                        scale = min(max(lastScale * value.magnification, 1), 4)
                    }
                    .onEnded { _ in
                        lastScale = scale
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                    scale = scale > 1 ? 1 : 2
                    lastScale = scale
                }
            }
    }
}
