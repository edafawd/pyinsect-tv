import Photos
import SwiftUI

/// Start screen: the newest photos from iCloud Photos. Pick one to identify it.
struct PhotoGridView: View {
    @StateObject private var library = PhotoLibrary()
    @State private var selected: PhotoItem?

    private let columns = [GridItem(.adaptive(minimum: 300, maximum: 360), spacing: 48)]

    var body: some View {
        ZStack {
            PyBackdrop()
            grid
        }
        .preferredColorScheme(.dark)
    }

    private var grid: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Pyinsect without the site")
                    .font(.system(size: 56, weight: .bold))
                    .foregroundColor(.pyCream)
                Text("Pick a photo of an insect to identify it. Menu goes back.")
                    .font(.system(size: 28))
                    .foregroundColor(.pyMuted)
            }
            .padding(.horizontal, 80)

            content
        }
        .padding(.top, 40)
        .onAppear { if library.access == .unknown { library.start() } }
        .fullScreenCover(item: $selected) { item in
            ResultView(item: item, library: library)
        }
    }

    @ViewBuilder private var content: some View {
        switch library.access {
        case .unknown:
            message("Opening your photos…")
        case .denied:
            message("""
            Pyinsect isn't allowed to see your photos.
            Allow it in Settings › Apps › Pyinsect (or Settings › General › Privacy › Photos).
            """)
        case .allowed where library.photos.isEmpty:
            message("""
            No photos yet.
            Turn on iCloud Photos in Settings › Users and Accounts › iCloud,
            then take insect photos on your phone with iCloud Photos on.
            """)
        case .allowed:
            ScrollView {
                LazyVGrid(columns: columns, spacing: 48) {
                    ForEach(library.photos) { item in
                        Button { selected = item } label: {
                            Thumbnail(asset: item.asset, library: library)
                        }
                        .buttonStyle(.card)
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 40)
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.title3)
            .foregroundColor(.pyCream)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One square photo in the grid.
private struct Thumbnail: View {
    let asset: PHAsset
    let library: PhotoLibrary
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.gray.opacity(0.25)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: 300, height: 300)
        .clipped()
        .onAppear {
            _ = library.thumbnail(for: asset, size: CGSize(width: 600, height: 600)) { image = $0 }
        }
    }
}
