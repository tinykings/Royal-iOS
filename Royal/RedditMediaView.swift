import AVKit
import Combine
import SwiftUI

enum RedditMedia {
    case image(URL, preview: URL?)
    case video(URL)

    var url: URL {
        switch self {
        case .image(let url, _), .video(let url): url
        }
    }

    var isVideo: Bool {
        if case .video = self { return true }
        return false
    }
}

extension FeedPost {
    var redditMedia: RedditMedia? {
        guard source == .reddit else { return nil }
        let link = Self.mediaURL(url)
        let preview = Self.mediaURL(image)
        if let video = Self.mediaURL(mediaVideo) {
            return .video(video)
        }
        // Older feed and saved records have only the link and thumbnail.
        if let link {
            if ["mp4", "mov", "m3u8"].contains(link.pathExtension.lowercased()) {
                return .video(link)
            }
            if link.host == "v.redd.it", link.pathComponents.count == 2 {
                return .video(link.appendingPathComponent("HLSPlaylist.m3u8"))
            }
        }
        guard let fullSize = redditImageURL ?? preview else { return nil }
        return .image(fullSize, preview: preview)
    }

    var redditImageURL: URL? {
        guard source == .reddit else { return nil }
        if let original = Self.mediaURL(mediaImage) { return original }
        guard let link = Self.mediaURL(url),
              ["jpg", "jpeg", "png", "gif", "webp", "avif"].contains(link.pathExtension.lowercased()) else { return nil }
        return link
    }

    private static func mediaURL(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), url.host != nil,
              url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }
}

struct RedditMediaView: View {
    @Environment(\.dismiss) private var dismiss
    let media: RedditMedia
    let title: String

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch media {
            case .video(let url):
                RedditVideoView(url: url)
            case .image(let url, let preview):
                RedditImageView(url: url, preview: preview, title: title)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(.regularMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .padding(12)
        }
        .preferredColorScheme(.dark)
    }
}

private struct RedditVideoView: View {
    let url: URL
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        Group {
            if let player, let item = player.currentItem {
                VideoPlayer(player: player)
                    .overlay {
                        if failed { Text("This video couldn’t be loaded.").padding() }
                    }
                    .onReceive(item.publisher(for: \.status)) { failed = $0 == .failed }
            } else {
                ProgressView()
                    .accessibilityLabel("Loading video")
            }
        }
        .task(id: url) {
            let player = AVPlayer(url: url)
            self.player = player
            player.play()
        }
        .onDisappear { player?.pause() }
    }
}

private struct RedditImageView: View {
    let url: URL
    let preview: URL?
    let title: String
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                ZoomableImage(image: image, title: title)
            } else if failed {
                Text("This image couldn’t be loaded.").padding()
            } else {
                ProgressView()
                    .accessibilityLabel("Loading image")
            }
        }
        .task(id: url) {
            let loaded = await ImageCache.load(url, fallback: preview)
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
        }
    }
}

private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let title: String

    func makeUIView(context: Context) -> ImageScrollView { ImageScrollView() }

    func updateUIView(_ scrollView: ImageScrollView, context: Context) {
        scrollView.imageView.accessibilityLabel = title
        guard scrollView.imageView.image !== image else { return }
        scrollView.imageView.image = image
        scrollView.fitImage()
    }
}

private final class ImageScrollView: UIScrollView, UIScrollViewDelegate {
    let imageView = UIImageView()
    private var viewport = CGSize.zero

    init() {
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 6
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = .image
        addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if viewport != bounds.size { fitImage() }
    }

    func fitImage() {
        viewport = bounds.size
        guard let size = imageView.image?.size, size.width > 0, size.height > 0,
              viewport.width > 0, viewport.height > 0 else { return }
        setZoomScale(minimumZoomScale, animated: false)
        let scale = min(viewport.width / size.width, viewport.height / size.height)
        imageView.frame = CGRect(origin: .zero, size: CGSize(width: size.width * scale, height: size.height * scale))
        contentSize = imageView.frame.size
        scrollViewDidZoom(self)
        contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let x = max(0, (bounds.width - imageView.frame.width) / 2)
        let y = max(0, (bounds.height - imageView.frame.height) / 2)
        contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale {
            setZoomScale(minimumZoomScale, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let width = bounds.width / 3
            let height = bounds.height / 3
            zoom(to: CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height), animated: true)
        }
    }
}
