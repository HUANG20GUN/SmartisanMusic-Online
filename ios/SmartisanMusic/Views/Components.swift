import SwiftUI
import UIKit

/// 锤子风基础色与图片加载。
enum Smartisan {
    static let pageBackground = UIColor.white
    static let primaryText = UIColor(white: 0.13, alpha: 1)
    static let secondaryText = UIColor(red: 0.54, green: 0.54, blue: 0.54, alpha: 1)
    static let accent = UIColor(red: 0.62, green: 0.17, blue: 0.15, alpha: 1)      // #9E2B25
    static let playbackRed = UIColor(red: 0.90, green: 0.25, blue: 0.25, alpha: 1) // #E64040
    static let divider = UIColor(white: 0.86, alpha: 1)

    static func image(_ name: String) -> UIImage? {
        if let image = UIImage(named: name) { return image }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    static func imageView(_ name: String) -> Image {
        if let image = image(name) {
            return Image(uiImage: image.withRenderingMode(.alwaysOriginal))
        }
        return Image(systemName: "music.note")
    }
}

/// 封面：异步加载在线封面，失败用黑胶/默认封面占位。
struct CoverView: View {
    var url: String
    var size: CGFloat
    var cornerRadius: CGFloat = 3

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                if let placeholder = Smartisan.image("noalbumcover_220") {
                    Image(uiImage: placeholder)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Rectangle().fill(Color(white: 0.93))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: url) {
            guard !url.isEmpty else { return }
            if let cached = ArtworkCache.shared.cachedImage(for: url) {
                image = cached
                return
            }
            image = await ArtworkCache.shared.image(for: url)
        }
    }
}

/// 歌曲行：封面 + 歌名 + 歌手/专辑，正在播放的一行标红。
struct SongRow: View {
    var song: NetEaseSong
    var isCurrent: Bool
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                CoverView(url: song.coverURL, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.name)
                        .font(.system(size: SmartisanMetrics.titleSize))
                        .foregroundColor(isCurrent ? Color(uiColor: Smartisan.playbackRed) : Color(uiColor: Smartisan.primaryText))
                        .lineLimit(1)
                    Text(song.artist.isEmpty ? song.album : "\(song.artist) · \(song.album)")
                        .font(.system(size: SmartisanMetrics.subtitleSize))
                        .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if isCurrent {
                    Image(systemName: "waveform")
                        .font(.system(size: 13))
                        .foregroundColor(Color(uiColor: Smartisan.playbackRed))
                }
            }
            .padding(.horizontal, SmartisanMetrics.horizontalPadding)
            .frame(height: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 白底细分隔线
struct RowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color(uiColor: Smartisan.divider))
            .frame(height: 0.5)
            .padding(.leading, 72)
    }
}

/// 拟物按钮：优先用原版按钮图，找不到退回系统图标。
struct SkeuomorphicButton: View {
    var imageName: String
    var fallbackSymbol: String
    var size: CGFloat = 46
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            if let image = Smartisan.image(imageName) {
                Image(uiImage: image.withRenderingMode(.alwaysOriginal))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.5))
                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
                    .frame(width: size, height: size)
            }
        }
        .buttonStyle(.plain)
    }
}

/// 顶栏：白底、左标题居中、右侧可选动作。
struct SmartisanNavigationBar: View {
    var title: String
    var showsBack: Bool = false
    var onBack: (() -> Void)? = nil
    var trailing: AnyView? = nil

    var body: some View {
        ZStack {
            Text(title)
                .font(.system(size: 18, weight: .medium))
                .foregroundColor(Color(uiColor: Smartisan.primaryText))
                .lineLimit(1)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 56)
            HStack {
                if showsBack {
                    Button {
                        onBack?()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundColor(Color(uiColor: Smartisan.primaryText))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                if let trailing {
                    trailing
                }
            }
        }
        .frame(height: SmartisanMetrics.navBarHeight)
        .background(Color.clear)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(uiColor: Smartisan.divider))
                .frame(height: 0.5)
        }
    }
}

/// 底部迷你播放条
struct MiniPlayerBar: View {
    @ObservedObject private var player = PlayerEngine.shared
    var onOpen: () -> Void

    var body: some View {
        if let song = player.currentSong {
            HStack(spacing: 8) {
                Button(action: onOpen) {
                    HStack(spacing: 12) {
                        CoverView(url: song.coverURL.isEmpty ? player.fallbackCover : song.coverURL, size: SmartisanMetrics.miniCover)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.name)
                                .font(.system(size: 16))
                                .foregroundColor(Color(uiColor: Smartisan.primaryText))
                                .lineLimit(1)
                            Text(song.artist)
                                .font(.system(size: 13))
                                .foregroundColor(Color(uiColor: Smartisan.secondaryText))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 0)
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 19))
                        .foregroundColor(Color(uiColor: Smartisan.primaryText))
                        .frame(width: 42, height: 42)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 17))
                        .foregroundColor(Color(uiColor: Smartisan.primaryText))
                        .frame(width: 42, height: 42)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 25)
                    .onEnded { value in
                        guard abs(value.translation.width) > 60,
                              abs(value.translation.width) > abs(value.translation.height) * 1.6 else { return }
                        if value.translation.width < 0 { player.next() } else { player.previous() }
                    }
            )
            .padding(.horizontal, 12)
            .frame(height: SmartisanMetrics.miniBarHeight)
            .background(Color.clear)
            .overlay(alignment: .top) {
                Rectangle().fill(Color(uiColor: Smartisan.divider)).frame(height: 0.5)
            }
        }
    }
}

/// 纸纹底：暖白底 + 安卓原版纹理（对比度已调到肉眼可见），全 App 统一。
struct PaperBackground: View {
    var body: some View {
        ZStack {
            Color(red: 0.973, green: 0.969, blue: 0.957)
            GeometryReader { proxy in
                if let tile = Smartisan.image("ablum_crosstexture_bg") {
                    Image(uiImage: tile)
                        .resizable(resizingMode: .tile)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .opacity(0.45)
                }
            }
        }
        .ignoresSafeArea()
    }
}

/// 全页统一的排版规格，避免每页各写一套。
enum SmartisanMetrics {
    static let navBarHeight: CGFloat = 50      // 安卓 title_bar_height 50dp
    static let rowHeight: CGFloat = 56
    static let coverSize: CGFloat = 44
    static let coverRadius: CGFloat = 3
    static let horizontalPadding: CGFloat = 16
    static let titleSize: CGFloat = 16
    static let subtitleSize: CGFloat = 12      // 安卓 text_size 12sp
    static let sectionTitleSize: CGFloat = 13  // 安卓 OnlineSectionHeader 13sp
    static let tabBarHeight: CGFloat = 54      // 安卓 smartisan_bottom_bar_height 54dp
    static let miniBarHeight: CGFloat = 67     // 安卓 playbackBarHeight 67dp（内容 61dp）
    static let miniCover: CGFloat = 50         // 安卓 daily_recommend_cover_width 50dp
}

/// 拟物按键：normal / down 两张原版图，按下有缩放与投影变化。
struct SkeuomorphicPressButton: View {
    var normalName: String
    var downName: String
    var fallbackSymbol: String
    var size: CGFloat = 52
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            EmptyView()
        }
        .buttonStyle(PressStyle(normalName: normalName, downName: downName, fallbackSymbol: fallbackSymbol, size: size))
    }
}

private struct PressStyle: ButtonStyle {
    var normalName: String
    var downName: String
    var fallbackSymbol: String
    var size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Group {
            if let normal = Smartisan.image(normalName) {
                if configuration.isPressed, let down = Smartisan.image(downName) {
                    Image(uiImage: down.withRenderingMode(.alwaysOriginal))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Image(uiImage: normal.withRenderingMode(.alwaysOriginal))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .offset(y: configuration.isPressed ? 1 : 0)
                }
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.52))
                    .foregroundColor(Color(uiColor: Smartisan.primaryText))
            }
        }
        .frame(width: size, height: size)
        .scaleEffect(configuration.isPressed ? 0.96 : 1)
        .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

/// 0.5pt 细分隔线
struct Hairline: View {
    var inset: CGFloat = 0
    var body: some View {
        Rectangle()
            .fill(Color(uiColor: Smartisan.divider))
            .frame(height: 0.5)
            .padding(.leading, inset)
    }
}
