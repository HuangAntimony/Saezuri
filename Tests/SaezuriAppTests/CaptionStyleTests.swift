import Testing
@testable import SaezuriApp

struct CaptionStyleTests {
    @Test func restoringDefaultTextAppearancePreservesWindowLayout() {
        let expected = CaptionStyle(vertical: true, horizontalPosition: 0.2, verticalPosition: 0.7, lineFraction: 0.45,
                                    horizontalHeight: 0.25, verticalWidth: 0.35, displayID: 42)
        var style = expected
        style.fontName = "Helvetica"
        style.size = 52
        style.red = 0.2
        style.green = 0.4
        style.blue = 0.6

        style.restoreDefaultTextAppearance()

        #expect(style == expected)
    }
}
