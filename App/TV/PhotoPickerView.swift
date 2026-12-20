import Photos
import SwiftUI

/// Picks photos from iCloud Photos for the page (it opens when the site asks for photos).
/// Multiple: tap photos to tick them, then "Use photos". Menu cancels.
struct PhotoPickerView: View {
    let multiple: Bool
    let onDone: ([PHAsset]) -> Void

    @StateObject private var library = PhotoLibrary()
    @State private var chosen: [String] = []

    private let columns = [GridItem(.adaptive(minimum: 300, maximum: 340), spacing: 44)]

    var body: some View {
        ZStack {
            PyBackdrop()
            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .center, spacing: 40) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(multiple ? "Choose photos" : "Choose a photo")
                            .font(.system(size: 56, weight: .bold))
                            .foregroundColor(.pyCream)
                        Text(multiple ? "Click photos to pick them, then Use photos. Menu goes back."
                                      : "Click a photo to use it. Menu goes back.")
                            .font(.system(size: 28))
                            .foregroundColor(.pyMuted)
                    }
                    Spacer()
                    if multiple {
                        Button(chosen.isEmpty ? "Use photos" : "Use \(chosen.count) photo\(chosen.count == 1 ? "" : "s")") {
                            finish()
                        }
                        .disabled(chosen.isEmpty)
                    }
                    Button("Cancel") { onDone([]) }
                }
                .padding(.horizontal, 90)

                content
            }
            .padding(.top, 50)
        }
        .onAppear { if library.access == .unknown { library.start() } }
        .onExitCommand { onDone([]) }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var content: some View {
        switch library.access {
        case .unknown:
            message("Opening your photos…")
        case .denied:
            message("Pyinsect isn't allowed to see your photos.\nAllow it in Settings › Apps › Pyinsect › Photos.")
        case .allowed where library.photos.isEmpty:
            message("No photos yet.\nTurn on iCloud Photos in Settings › Users and Accounts › iCloud,\nthen take insect photos on your phone.")
        case .allowed:
            ScrollView {
                LazyVGrid(columns: columns, spacing: 44) {
                    ForEach(library.photos) { item in
                        Button { toggle(item) } label: {
                            PickerThumbnail(asset: item.asset, library: library,
                                            number: chosen.firstIndex(of: item.id).map { $0 + 1 })
                        }
                        .buttonStyle(.card)
                    }
                }
                .padding(.horizontal, 90)
                .padding(.vertical, 40)
            }
        }
    }

    private func toggle(_ item: PhotoItem) {
        guard multiple else { return onDone([item.asset]) }
        if let index = chosen.firstIndex(of: item.id) {
            chosen.remove(at: index)
        } else {
            chosen.append(item.id)
        }
    }

    private func finish() {
        let byID = Dictionary(uniqueKeysWithValues: library.photos.map { ($0.id, $0.asset) })
        onDone(chosen.compactMap { byID[$0] })
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 34))
            .foregroundColor(.pyCream)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct PickerThumbnail: View {
    let asset: PHAsset
    let library: PhotoLibrary
    let number: Int?
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                Color.white.opacity(0.08)
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .frame(width: 300, height: 300)
            .clipped()
            if let number {
                Text("\(number)")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundColor(.pyNight)
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(Color.pyMint))
                    .padding(12)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.pyMint, lineWidth: number == nil ? 0 : 8))
        .onAppear {
            _ = library.thumbnail(for: asset, size: CGSize(width: 600, height: 600)) { image = $0 }
        }
    }
}
