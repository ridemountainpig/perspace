import AppKit
import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Preview column on the right of the file area: one selected item shows a large thumbnail and info; multiple items show the count and total size; nothing selected shows the current folder.
/// Can be turned off in Settings; collapses automatically when the column is too narrow (e.g. one pane of a split view).
enum PreviewPanelPreference {
    private static let key = "showPreviewPanel"

    /// On by default
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            NotificationCenter.default.post(name: .previewPanelPreferenceChanged, object: nil)
        }
    }

    /// Width of the preview column
    static let width: CGFloat = 236
    /// The file area must be at least this wide to show the preview column (so files still have enough room after subtracting it)
    static let minimumCardWidth: CGFloat = 600
}

extension Notification.Name {
    static let previewPanelPreferenceChanged = Notification.Name("Perspace.previewPanelPreferenceChanged")
}

/// Outer wrapper of the preview panel: pass nil when hidden so it stops observing the model
struct PreviewPanelContainer: View {
    let model: BrowserModel?

    var body: some View {
        if let model { PreviewPanel(model: model) }
    }
}

struct PreviewPanel: View {
    @ObservedObject var model: BrowserModel

    var body: some View {
        let selected = model.selectedItems
        ScrollView {
            Group {
                if selected.count == 1, let item = selected.first {
                    PreviewSingleItem(item: item, size: model.size(of: item))
                        .id(item.url)
                } else if selected.count > 1 {
                    PreviewMultiple(items: selected, total: model.selectedTotalSize)
                } else if let url = model.currentURL {
                    PreviewFolder(url: url, title: model.currentTitle, count: model.displayItems.count)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        // No divider: an inset, lightly tinted rounded panel separates naturally from the file area (no extra line next to the scroller)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(0.035)))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.leading, 4)
        .padding(.trailing, 8)
        .padding(.top, 2)
        .padding(.bottom, 8)
    }
}

// MARK: - Single item

private struct PreviewSingleItem: View {
    let item: FileItem
    let size: Int64?
    @State private var thumbnail: NSImage?
    @State private var details: PreviewDetails?
    /// The item currently being loaded. Used to tell whether the item changed when a thumbnail arrives late (item is copied into the callback, so it can't be compared)
    @State private var loadingURL: URL?
    /// Thumbnail still being generated: cancelled when the item changes (holding an arrow key down) or the panel closes, so a long queue doesn't build up in the background
    @State private var pendingThumbnail: (item: FileItem, token: Int)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PreviewImage(image: thumbnail ?? IconCache.icon(for: item), isThumbnail: thumbnail != nil)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(4)
                    .textSelection(.enabled)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            PreviewInfoSection(rows: rows, copyPath: item.url.path)
        }
        .task(id: item.url) { await load() }
        .onDisappear { cancelPendingThumbnail() }
    }

    private func cancelPendingThumbnail() {
        guard let p = pendingThumbnail else { return }
        pendingThumbnail = nil
        IconCache.cancelThumbnail(for: p.item, size: PreviewPanelPreference.width, token: p.token)
    }

    private var subtitle: String {
        let kind = item.isDirectory ? L("Folder") : item.kind
        guard let size else { return kind }
        return kind.isEmpty ? FileContentViewController.formatSize(size) : "\(kind) · \(FileContentViewController.formatSize(size))"
    }

    private var rows: [(String, String)] {
        var rows: [(String, String)] = []
        if let d = details {
            if let pixels = d.pixelSize { rows.append((L("Dimensions"), pixels)) }
            if let duration = d.duration { rows.append((L("Duration"), duration)) }
            if let count = d.itemCount { rows.append((L("Items"), L("%ld", count))) }
            if let created = d.created { rows.append((L("Created"), Self.dateFormatter.string(from: created))) }
        }
        if let modified = item.modified { rows.append((L("Date Modified"), Self.dateFormatter.string(from: modified))) }
        rows.append((L("Locations"), (item.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath))
        return rows
    }

    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    private func load() async {
        let item = item
        let url = item.url
        cancelPendingThumbnail()
        loadingURL = url
        thumbnail = nil
        details = nil
        if IconCache.hasThumbnail(item) {
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            if let cached = IconCache.cachedThumbnail(for: item, size: PreviewPanelPreference.width) {
                thumbnail = cached
            } else {
                let token = IconCache.requestThumbnail(for: item, size: PreviewPanelPreference.width, scale: scale) { image in
                    // The selection may have moved to another item by the time the thumbnail arrives
                    guard loadingURL == url else { return }
                    pendingThumbnail = nil
                    thumbnail = image
                }
                pendingThumbnail = token.map { (item, $0) }
            }
        }
        let loaded = await PreviewDetails.load(for: item)
        if !Task.isCancelled { details = loaded }
    }
}

/// Extra info read in the background (image dimensions, media duration, folder item count, creation date)
private struct PreviewDetails {
    var created: Date?
    var pixelSize: String?
    var duration: String?
    var itemCount: Int?

    static func load(for item: FileItem) async -> PreviewDetails {
        let url = item.url
        let work = Task.detached(priority: .userInitiated) { () -> PreviewDetails in
            var d = PreviewDetails()
            d.created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            if item.isDirectory {
                d.itemCount = countItems(in: url)
            } else if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
                d.pixelSize = "\(w) × \(h)"
            }
            return d
        }
        // Stop background reads when the item changes too (counting items in a large folder can take a while)
        var d = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if Task.isCancelled { return d }
        // Video and audio: read the duration (and the video's dimensions)
        if !item.isDirectory, d.pixelSize == nil, let type = UTType(filenameExtension: url.pathExtension),
           type.conforms(to: .audiovisualContent) {
            let asset = AVURLAsset(url: url)
            if let duration = try? await asset.load(.duration), duration.seconds.isFinite, duration.seconds > 0 {
                d.duration = formatDuration(duration.seconds)
            }
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let size = try? await track.load(.naturalSize), size.width > 0 {
                d.pixelSize = "\(Int(abs(size.width))) × \(Int(abs(size.height)))"
            }
        }
        return d
    }

    /// Number of items in the folder (excluding hidden files, not recursive); nil if cancelled
    private static func countItems(in url: URL) -> Int? {
        guard let e = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants]) else { return nil }
        var count = 0
        while e.nextObject() != nil {
            count += 1
            if count % 1000 == 0, Task.isCancelled { return nil }
        }
        return count
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

// MARK: - Multiple items, current folder

private struct PreviewMultiple: View {
    let items: [FileItem]
    /// Only set once every size is known (not while folders are still being sized). Comes from the model's cached total,
    /// instead of building an array of every selected item's size on each redraw.
    let total: Int64?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Icons of the first three items stacked on top of each other
            ZStack {
                ForEach(Array(items.prefix(3).enumerated().reversed()), id: \.offset) { index, item in
                    Image(nsImage: IconCache.icon(for: item))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 96, height: 96)
                        .rotationEffect(.degrees(Double(index) * -6))
                        .offset(x: CGFloat(index) * -10, y: CGFloat(index) * 4)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 140)

            VStack(alignment: .leading, spacing: 3) {
                Text(L("%ld items selected", items.count))
                    .font(.system(size: 13, weight: .semibold))
                if let total {
                    Text(FileContentViewController.formatSize(total))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct PreviewFolder: View {
    let url: URL
    let title: String
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PreviewImage(image: IconCache.icon(for: url), isThumbnail: false)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(3)
                Text(L("%ld items", count))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Text(L("Select an item to see a preview"))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
    }
}

// MARK: - Shared

private struct PreviewImage: View {
    let image: NSImage
    /// Real thumbnails (images, videos) get rounded corners and a subtle shadow; icons are shown as-is
    let isThumbnail: Bool

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: isThumbnail ? .infinity : 128, maxHeight: isThumbnail ? 220 : 128)
            .clipShape(RoundedRectangle(cornerRadius: isThumbnail ? 6 : 0, style: .continuous))
            .shadow(color: .black.opacity(isThumbnail ? 0.12 : 0), radius: 3, y: 1)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 140)
    }
}

private struct PreviewInfoSection: View {
    let rows: [(String, String)]
    /// The item's full path: the last row (位置, "Location") gets a button that copies it
    var copyPath: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Information"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Divider()
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index == rows.count - 1, let copyPath {
                    CopyablePathRow(label: row.0, value: row.1, path: copyPath)
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.0)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                        Text(row.1)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }
}

/// The location row is itself the copy button: a quiet copy icon at its end, a light highlight on hover,
/// and a click briefly swaps the path for a confirmation
private struct CopyablePathRow: View {
    let label: String
    let value: String
    let path: String
    @State private var copied = false
    @State private var hovering = false

    var body: some View {
        Button(action: copy) {
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    ZStack(alignment: .leading) {
                        Text(value)
                            .lineLimit(3)
                            .truncationMode(.middle)
                            .opacity(copied ? 0 : 1)
                        Label(L("Path Copied"), systemImage: "checkmark")
                            .foregroundStyle(Color.accentColor)
                            .opacity(copied ? 1 : 0)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    // Always shown, quietly; darker on hover. Hidden while the confirmation shows its own checkmark
                    Image(systemName: "square.on.square")
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(hovering ? .secondary : .tertiary)
                        .opacity(copied ? 0 : 1)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.06 : 0)))
            // Line the text up with the rows above; the highlight reaches a little past them
            .padding(.horizontal, -6)
            .padding(.vertical, -4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.easeOut(duration: 0.15), value: copied)
        .help(L("Copy Full Path"))
        .accessibilityLabel(L("Copy Full Path"))
    }

    private func copy() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(path, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }
}
