import SwiftUI
import UIKit

/// 单图灯箱：左右分页浏览、双指缩放/拖动、双击缩放、手指上滑退出
struct ShotViewer: View {
    @Environment(\.dismiss) private var dismiss
    let images: [UIImage]
    let title: String
    @State private var index: Int
    @State private var zoomed = false
    @State private var dragY: CGFloat = 0

    init(images: [UIImage], title: String, startIndex: Int = 0) {
        self.images = images
        self.title = title
        _index = State(initialValue: startIndex)
    }

    private var backgroundOpacity: Double {
        dragY < 0 ? max(0.2, 1 - Double(-dragY) / 320) : 1
    }

    var body: some View {
        ZStack {
            Color.black.opacity(backgroundOpacity).ignoresSafeArea()
            if images.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary)
                    Text("图片加载失败").font(.subheadline).foregroundStyle(.secondary)
                }
            } else {
                TabView(selection: $index) {
                    ForEach(Array(images.enumerated()), id: \.offset) { idx, img in
                        ZoomableImage(image: img, zoomed: $zoomed)
                            .tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .scrollDisabled(zoomed)
                .ignoresSafeArea()
                .offset(y: dragY)
                .scaleEffect(dragY < 0 ? max(0.86, 1 + Double(dragY) / 900) : 1)
            }
            topBar
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { v in
                    guard !zoomed else { return }
                    if v.translation.height < -8 && abs(v.translation.height) > abs(v.translation.width) {
                        dragY = v.translation.height
                    }
                }
                .onEnded { v in
                    if !zoomed && v.translation.height < -100 {
                        dismiss()
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { dragY = 0 }
                    }
                }
        )
        .preferredColorScheme(.dark)
        .statusBarHidden(false)
        .onChange(of: index) { _, _ in
            zoomed = false
            dragY = 0
        }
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
            VStack(spacing: 4) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
                Text("双指缩放 · 上滑退出")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(.bottom, 14)
        }
    }
}

struct ZoomableImage: View {
    let image: UIImage
    @Binding var zoomed: Bool

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .scaleEffect(scale)
                .offset(offset)
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in
                            let s = min(max(lastScale * value.magnification, 1), 5)
                            scale = s
                            zoomed = s > 1.02
                        }
                        .onEnded { _ in
                            lastScale = scale
                            zoomed = scale > 1.02
                            if scale <= 1.02 { resetZoom() }
                        }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { v in
                            guard scale > 1.02 else { return }
                            offset = CGSize(
                                width: lastOffset.width + v.translation.width,
                                height: lastOffset.height + v.translation.height
                            )
                        }
                        .onEnded { _ in
                            guard scale > 1.02 else { return }
                            lastOffset = offset
                        }
                )
                .onTapGesture(count: 2) {
                    if scale > 1.02 {
                        resetZoom()
                    } else {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            scale = 2.2
                            lastScale = 2.2
                            zoomed = true
                        }
                    }
                }
        }
        .clipped()
    }

    private func resetZoom() {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            scale = 1
            lastScale = 1
            offset = .zero
            lastOffset = .zero
            zoomed = false
        }
    }
}
