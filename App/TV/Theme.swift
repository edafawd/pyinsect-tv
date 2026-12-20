import SwiftUI
import UIKit

/// Pyinsect's colors (the site's assets/site.css, night theme).
enum Theme {
    static let green = UIColor(red: 47 / 255, green: 107 / 255, blue: 69 / 255, alpha: 1)
    static let night = UIColor(red: 21 / 255, green: 36 / 255, blue: 27 / 255, alpha: 1)
    static let surface = UIColor(red: 24 / 255, green: 32 / 255, blue: 27 / 255, alpha: 1)
    static let mint = UIColor(red: 134 / 255, green: 211 / 255, blue: 161 / 255, alpha: 1)
    static let cream = UIColor(red: 243 / 255, green: 245 / 255, blue: 239 / 255, alpha: 1)
    static let muted = UIColor(red: 163 / 255, green: 178 / 255, blue: 168 / 255, alpha: 1)
    static let alert = UIColor(red: 1, green: 143 / 255, blue: 128 / 255, alpha: 1)
}

extension Color {
    static let pyGreen = Color(Theme.green)
    static let pyNight = Color(Theme.night)
    static let pyMint = Color(Theme.mint)
    static let pyCream = Color(Theme.cream)
    static let pyMuted = Color(Theme.muted)
    static let pyAlert = Color(Theme.alert)
}

/// The site's backdrop: deep green with a lighter glow in the top left.
struct PyBackdrop: View {
    var body: some View {
        ZStack {
            Color.pyNight
            RadialGradient(colors: [Color.pyGreen.opacity(0.85), .clear], center: .topLeading,
                           startRadius: 40, endRadius: 1500)
        }
        .ignoresSafeArea()
    }
}
