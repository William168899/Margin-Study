import CoreGraphics
import CoreText
import Foundation

@main
struct ReadingChecks {
    private static let points = CGSize(width: 1100, height: 860)

    static func main() async throws {
        let start = ProcessInfo.processInfo.systemUptime
        await QuestionImage.recognitionPreparation.value
        print("Background preparation in ms", Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
        let quiz = try draw(["1. Which planet is closest to the Sun?", "A. Mars", "B. Mercury", "C. Jupiter", "D. Neptune",
                             "", "2. Which energy source is renewable?", "A. Natural gas", "B. Coal", "C. Wind", "D. Oil",
                             "", "3. Which of these numbers is prime?", "A. 6", "B. 7", "C. 9", "D. 12"])
        let math = try draw(["18 + 6 ="])
        let region = quiz.cropping(to: CGRect(x: 200, y: 530, width: 1450, height: 448))!
        let bounds = CGRect(origin: .zero, size: points)
        func point(_ image: CGImage, _ top: CGFloat) throws -> ImportedQuestionImage {
            try PreviewCapture.readQuestion(in: image, bounds: bounds, pointer: CGPoint(x: 226, y: points.height-top))
        }
        let captured = try point(quiz, 298)
        let arithmetic = try point(math, 68)
        let area = try QuestionImage.read(crop: region)
        for image in [captured, area] {
            let text = image.text.lowercased()
            guard text.contains("natural gas") && text.contains("renewable") && text.contains("wind") && text.contains("coal") &&
                    text.contains("oil") && !text.contains("mercury") && !text.contains("prime") else {
                throw CheckError("Read wrong question or missed options")
            }
        }
        let value = try StudyTutor.capturedArithmeticSolution(to: arithmetic.text)
        guard value?.value == "24" else { throw CheckError("Arithmetic not recognized") }
        let compound = try point(draw(["18 + 6 × (4 − 1) ="]), 68)
        guard try StudyTutor.capturedArithmeticSolution(to: compound.text)?.value == "36" else {
            throw CheckError("Compound expression was not read correctly")
        }
        print("Question, answer choices and both arithmetic examples passed.")
        try await checkSmallExpression(in: bounds)
        var pointTimes = [Double](), areaTimes = [Double](), mathTimes = [Double]()
        for _ in 0..<9 {
            let a = ProcessInfo.processInfo.systemUptime
            let first = try point(quiz, 298)
            let b = ProcessInfo.processInfo.systemUptime
            let second = try QuestionImage.read(crop: region)
            let c = ProcessInfo.processInfo.systemUptime
            let calculation = try point(math, 68)
            let solution = try StudyTutor.capturedArithmeticSolution(to: calculation.text)
            let d = ProcessInfo.processInfo.systemUptime
            guard first.text == captured.text, second.text == area.text, solution?.value == "24" else {
                throw CheckError("Unstable read")
            }
            pointTimes.append((b-a)*1_000)
            areaTimes.append((c-b)*1_000)
            mathTimes.append((d-c)*1_000)
        }
        for (name, times) in [("Hover",pointTimes), ("Area",areaTimes), ("Math",mathTimes)] {
            print(name, "median ms", String(format: "%.1f", times.sorted()[times.count/2]), "n", times.count)
        }
    }

    private enum Page { case worksheet, light, selected, dark }

    private static func checkSmallExpression(in bounds: CGRect) async throws {
        // No plan instance is attached. A failure to solve locally cannot send a request.
        let offline = PracticeProviderConfiguration(kind: .chatGPT, model: "offline check")
        for style in [Page.light, .selected, .dark] {
            let image = try draw(["1+1="], page: style)
            let hover = try PreviewCapture.readQuestion(in: image, bounds: bounds, pointer: CGPoint(x: 175, y: 511))
            let area = try QuestionImage.read(crop: image.cropping(to: CGRect(x: 270, y: 630, width: 180, height: 115))!)
            for (mode, crop) in [("Hover", hover), ("Area", area)] {
                let answer = try await PracticeProvider.solve(crop, configuration: offline)
                guard answer.status == .answered, answer.answer == "2" else {
                    throw CheckError("\(mode) failed to read 1+1= on a \(style) page")
                }
            }
        }
        print("1+1= returned 2 in both modes on light, selected and dark text samples.")
    }

    private static func draw(_ lines: [String], page: Page = .worksheet) throws -> CGImage {
        let context = CGContext(data: nil, width: Int(points.width)*2, height: Int(points.height)*2,
                                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.scaleBy(x: 2, y: 2)
        context.setFillColor(CGColor(gray: page == .dark ? 0.12 : 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: points))
        if page == .selected {
            context.setFillColor(CGColor(red: 0.65, green: 0.79, blue: 1, alpha: 1))
            context.fill(CGRect(x: 159, y: 501, width: 42, height: 20))
        }
        let small = page != .worksheet
        let font = CTFontCreateWithName((small ? "Arial" : "Helvetica") as CFString, small ? 15 : 23, nil)
        let color = CGColor(gray: page == .dark ? 1 : 0, alpha: 1)
        let origin = small ? CGPoint(x: 160, y: 506) : CGPoint(x: 134, y: points.height - 76)
        for (index, text) in lines.enumerated() where !text.isEmpty {
            let string = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
            ])
            context.textPosition = CGPoint(x: origin.x, y: origin.y - CGFloat(index)*38)
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
        }
        return context.makeImage()!
    }

    struct CheckError: Error { let message: String; init(_ message: String) { self.message = message } }
}
