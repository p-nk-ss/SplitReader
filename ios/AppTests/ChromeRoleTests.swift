import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The tabs' roles (`ChromeRole`): readable on every ground they may stand on, in every palette, and
/// growing with Dynamic Type.
@MainActor
struct ChromeRoleTests {
    private static func contrast(_ a: UIColor, _ b: UIColor) -> Double {
        ProminentButtonTests.Pixel(a).contrast(ProminentButtonTests.Pixel(b))
    }

    @Test("every role reads at least 4.5:1 on each of its grounds, in every palette", arguments: ReaderThemeKey.allCases)
    func contrast(_ key: ReaderThemeKey) {
        let palette = ReaderPalette.of(key)
        for role in ChromeRole.allCases {
            #expect(!role.grounds.isEmpty, "\(role) stands nowhere")
            for ground in role.grounds {
                let ratio = Self.contrast(role.color(palette), ground.color(palette))
                #expect(ratio >= 4.5, "\(key): \(role) on \(ground) reads \(ratio):1")
            }
        }
    }

    @Test("titles, rows and buttons are Newsreader, small capitals and codes JetBrains Mono; hints and errors are italic")
    func faces() {
        for role in ChromeRole.allCases {
            let font = role.uiFont(.large)
            #expect(font.familyName.hasPrefix(role.isMono ? "JetBrains Mono" : "Newsreader"), "\(role): \(font.familyName)")
            let italic = font.fontName.contains("Italic")
            #expect(italic == (role == .hint || role == .errorText), "\(role): \(font.fontName)")
        }
        #expect(ChromeRole.allCases.filter(\.isMono) == [.eyebrow, .badge, .selectedBadge])
        #expect(ChromeRole.rowTitle.uiFont(.large, italic: true).fontName.contains("Italic"))
    }

    @Test("every role grows with the text size, up to the largest")
    func scales() {
        for role in ChromeRole.allCases {
            let sizes = [DynamicTypeSize.small, .large, .xxxLarge, .accessibility5].map { role.uiFont($0).pointSize }
            #expect(sizes == sizes.sorted() && Set(sizes).count == sizes.count, "\(role): \(sizes)")
        }
    }
}
