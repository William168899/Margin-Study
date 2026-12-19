import CoreGraphics
import Foundation

@main
struct WindowCaptureChecks {
    typealias Row = PreviewCaptureGeometry.Row

    static func main() throws {
        let rows = [
            row("1. Which number is prime?", top: 80),
            row("A. 6", top: 115),
            row("B. 7", top: 150),
            row("Bookmarks", top: 220, left: 2, width: 130),
            row("Reading List", top: 265, left: 2, width: 145),
            row("Is the Earth a planet?", top: 270),
            row("Favorites", top: 306, left: 2, width: 110),
            row("A. True", top: 312),
            row("B. False", top: 354),
            row("Question 3", top: 450),
            row("Which graph has a negative slope?", top: 490),
            row("A. Left", top: 540),
            row("B. Right", top: 580)
        ]

        for scale: CGFloat in [1, 2] {
            let size = CGSize(width: 1000 * scale, height: 800 * scale)
            let question = try PreviewCaptureGeometry.questionRectangle(
                rows: rows, pointer: CGPoint(x: 0.4, y: 0.35), tilePoints: tile, pixels: size
            )
            precondition(question.minX > 147 * scale && question.minX < 280 * scale)
            precondition(question.minY > 170 * scale && question.minY < 270 * scale)
            precondition(question.maxY > 374 * scale && question.maxY < 450 * scale)
            let text = PreviewCaptureGeometry.recognizedText(in: question, rows: rows, pixels: size)
            precondition(text == "Is the Earth a planet?\nA. True\nB. False")
            let partial = CGRect(x: 310 * scale, y: 250 * scale, width: 600 * scale, height: 124 * scale)
            precondition(PreviewCaptureGeometry.recognizedText(in: partial, rows: rows, pixels: size) == nil)
            var uncertain = rows
            uncertain[7].confidence = 0.1
            precondition(PreviewCaptureGeometry.recognizedText(in: question, rows: uncertain, pixels: size) == nil)
            precondition(PreviewCaptureGeometry.recognizedText(in: question, rows: [], pixels: size) == nil)

            let labeled = try PreviewCaptureGeometry.questionRectangle(
                rows: rows, pointer: CGPoint(x: 0.4, y: 0.69), tilePoints: tile, pixels: size
            )
            precondition(labeled.minY < 450 * scale && labeled.minY > 375 * scale)
            precondition(labeled.maxY >= 600 * scale)
        }
        print("Mixed question, sidebar and numbered heading checks passed.")
    }

    private static let tile = CGSize(width: 1000, height: 800)

    private static func row(_ text: String, top: CGFloat, left: CGFloat = 280, width: CGFloat = 400) -> Row {
        let box = CGRect(x: left / tile.width, y: 1 - (top + 20) / tile.height,
                         width: width / tile.width, height: 20 / tile.height)
        return Row(text: text, box: box)
    }
}
