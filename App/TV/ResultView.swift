import ImageIO
import SwiftUI
import UIKit

/// Shows one photo and what Pyinsect thinks it is. The Menu / Back button goes back to the grid.
struct ResultView: View {
    let item: PhotoItem
    let library: PhotoLibrary
    @Environment(\.presentationMode) private var presentationMode

    private enum Stage {
        case downloading(Double)
        case identifying
        case done(Identification)
        case failed(String)
    }

    @State private var stage: Stage = .downloading(0)
    @State private var preview: UIImage?

    var body: some View {
        ZStack {
            PyBackdrop()
            content
        }
        .preferredColorScheme(.dark)
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 80) {
            ZStack {
                Color.black.opacity(0.3)
                if let preview {
                    Image(uiImage: preview).resizable().scaledToFit()
                }
            }
            .frame(width: 860, height: 860)
            .cornerRadius(16)

            VStack(alignment: .leading, spacing: 28) {
                details
                Spacer(minLength: 0)
                Button("Pick another photo") { presentationMode.wrappedValue.dismiss() }
            }
            .frame(maxWidth: .infinity, maxHeight: 860, alignment: .topLeading)
        }
        .padding(80)
        .onExitCommand { presentationMode.wrappedValue.dismiss() }
        .onAppear(perform: load)
    }

    @ViewBuilder private var details: some View {
        switch stage {
        case .downloading(let progress):
            Text(progress > 0 ? "Downloading from iCloud… \(Int(progress * 100))%" : "Opening photo…")
                .font(.title2)
        case .identifying:
            Text("Identifying…").font(.title2)
        case .failed(let text):
            Text(text).font(.title2)
        case .done(let result):
            ResultDetails(result: result)
        }
    }

    private func load() {
        library.originalData(for: item.asset, progress: { stage = .downloading($0) }) { data, orientation in
            guard let data else {
                DispatchQueue.main.async { stage = .failed("This photo could not be downloaded from iCloud.") }
                return
            }
            DispatchQueue.main.async {
                stage = .identifying
                preview = makePreview(data)
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let next: Stage
                do {
                    let result = try Shared.identifier.get()
                        .identify(photoData: data, orientation: orientation)
                    next = .done(result)
                } catch {
                    next = .failed("Something went wrong: \(error.localizedDescription)")
                }
                DispatchQueue.main.async { stage = next }
            }
        }
    }
}

/// A screen-sized copy of the photo, upright.
private func makePreview(_ data: Data) -> UIImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 1600,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { return nil }
    return UIImage(cgImage: image)
}

private let invasiveRed = Color.pyAlert

/// The verdict, the best three guesses, and what to do next.
private struct ResultDetails: View {
    let result: Identification

    var body: some View {
        let best = result.guesses[0]
        VStack(alignment: .leading, spacing: 28) {
            switch result.verdict {
            case .identified:
                if best.invasive {
                    Text("⚠ Possible invasive species")
                        .font(.headline)
                        .foregroundColor(invasiveRed)
                }
                Text(best.commonName)
                    .font(.largeTitle.bold())
                    .foregroundColor(best.invasive ? invasiveRed : .pyCream)
                Text(best.scientificName).font(.title3).italic()
                Text("\(Int(best.confidence.rounded()))% sure").font(.title3)
                if best.invasive {
                    Text("Report it: open the Pyinsect site on your phone and send this photo.")
                        .font(.body)
                }
            case .notInList:
                Text("Insect not in my list").font(.largeTitle.bold())
                Text("Pyinsect doesn't know this insect, so it can't say what it is.")
                    .font(.title3)
            case .unsure:
                Text("Unable to determine").font(.largeTitle.bold())
                Text("Try a sharper photo where the insect fills more of the picture.")
                    .font(.title3)
            }

            VStack(alignment: .leading, spacing: 14) {
                Text("Best guesses").font(.headline).foregroundColor(.secondary)
                ForEach(Array(result.guesses.enumerated()), id: \.offset) { _, guess in
                    GuessRow(guess: guess)
                }
            }
            .padding(.top, 12)

            Text("AI might not always be correct.")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }
}

private struct GuessRow: View {
    let guess: Guess

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(guess.commonName).font(.body.bold())
                Text(guess.scientificName).font(.body).italic().foregroundColor(.secondary)
                Spacer()
                Text(String(format: "%.1f%%", guess.confidence)).font(.body.monospacedDigit())
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.gray.opacity(0.3))
                    Capsule()
                        .fill(guess.invasive ? invasiveRed : Color.pyMint)
                        .frame(width: geometry.size.width * guess.confidence / 100)
                }
            }
            .frame(height: 10)
        }
    }
}
