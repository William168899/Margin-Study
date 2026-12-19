import CoreGraphics
import Foundation
import ImageIO

@main
struct ArithmeticChecks {
    static func main() async throws {
        let cases = [
            ("1+1=", "2"),
            ("\u{FEFF}1\u{200B}+1=\u{200B}", "2"),
            ("1+1\u{2060}=\u{00A0}?\n", "2"),
            ("１＋１＝", "2"),
            ("Calculate 6×(4−1) =\u{202C}", "18"),
            ("18 + 6 × (4 − 1)?", "36")
        ]

        let capturedCases = cases + [
            ("  \n1+1=\n", "2"),
            ("12. 1+1 = ___", "2"),
            ("(4) 1.5 + 2 = □", "3.5"),
            ("2) 3 × 4 = ☐", "12"),
            ("1.1+1=", "2.1"),
            ("1÷0=", "Undefined"),
            ("18+6x（4-1）=", "36"),
            ("3 X 8 = ___", "24")
        ]
        let jpeg = makeJPEG()
        for kind in PracticeProviderKind.allCases {
            // An invalid model ID prevents this check from making an API request.
            let configuration = PracticeProviderConfiguration(kind: kind, model: "offline check")
            for (question, expected) in cases {
                let answer = try await PracticeProvider.respond(
                    to: question, mode: .explain, image: nil, configuration: configuration
                )
                precondition(answer.contains("The result is \(expected)."), "Unexpected answer for \(question): \(answer)")
            }
            let hint = try await PracticeProvider.respond(
                to: "1+1=\u{200B}", mode: .hint, image: nil, configuration: configuration
            )
            precondition(hint.contains("place values") && !hint.contains("The result is"))
            for (text, expected) in capturedCases {
                let image = ImportedQuestionImage(text: text, jpeg: jpeg)
                let answer = try await PracticeProvider.solve(image, configuration: configuration)
                precondition(answer.status == .answered && answer.questionType == .numerical)
                precondition(answer.answer == expected, "Unexpected capture result for \(text): \(answer.answer)")
                precondition(!answer.explanation.isEmpty && answer.selectedOptions.isEmpty)
            }
        }

        for question in ["1+1=3", "2+2=4, explain", "1 2 + 1=", "1\u{2062}2+1"] {
            let answer = try StudyTutor.arithmeticAnswer(to: question, mode: .explain)
            precondition(answer == nil, "The calculator should leave \(question) for the answer provider.")
        }

        for text in ["1+1=\nA. 1\nB. 2", "1 +\n1 =", "1+1=\n2+2=", "1+1=3", "1+1=___ cm", "2+□=5",
                     "2x + 4 = 10", "6x = 12", "What is x?", "2x(3 + 4)", "2x + 1 ="] {
            let answer = try StudyTutor.capturedArithmeticSolution(to: text)
            precondition(answer == nil, "The crop needs context: \(text)")
        }

        print("Arithmetic checks passed for every answer provider.")
    }

    private static func makeJPEG() -> Data {
        let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
