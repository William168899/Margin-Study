import AppKit
import SwiftUI

@main
struct MenuChecks {
    static func main() throws {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        func title(_ answer: MenuAnswer) -> String {
            let status = StudyMenuState.result(answer, crop: nil).status
            let value = status.title(font: font)
            precondition(!value.isEmpty && !value.contains("\n"))
            let size = MathNotation.statusText(value, font: font)?.size()
                ?? (value as NSString).size(withAttributes: [.font: font])
            precondition(size.width <= 140)
            precondition(value != "Ready")
            return value
        }
        func reply(_ text: String) -> MenuAnswer { MenuAnswer(editor: text, mode: .explain) }
        func choices(_ options: [String]) -> MenuAnswer {
            MenuAnswer(capture: PracticeAnswer(questionType: options.count == 1 ? .singleChoice : .selectAll,
                                              answer: options.joined(separator: "\n"), explanation: "Reason",
                                              selectedOptions: options, status: .answered))
        }

        for (question, expected) in [("1+1=", "2"), ("18 + 6 × (4 − 1)", "36"), ("1÷0=", "Undefined"),
                                     ("1÷4=", "0.25"), ("-3+1=", "-2")] {
            let text = try StudyTutor.arithmeticAnswer(to: question, mode: .explain)!
            let answer = reply(text)
            precondition(title(answer) == expected && !answer.explanation.isEmpty, "Incorrect menu value for \(question)")
        }
        precondition(title(reply("The answer is **36**.\n\nFirst, subtract 1.")) == "36")
        precondition(title(reply("**Answer:** 1.25 m/s\n\nDivide by time.")) == "1.25 m/s")
        let wind = reply("**C. Wind.** Wind forms naturally.")
        precondition(title(wind) == "C. Wind" && wind.explanation == "Wind forms naturally.")
        precondition(title(reply("**A and C.** Both are prime.")) == "A and C")
        let notation: [(String, String)] = [
            ("sqrt(16)", "√16"), ("sqrt(x^2 + 9)", "√(x² + 9)"), ("sqrt(x)^2", "(√x)²"),
            ("sqrt(1+sqrt(4))", "√(1+√4)"), ("2**3", "2³"), ("pow(x, 4)", "x⁴"),
            ("(a + b)^12", "(a + b)¹²"), ("2 ^ -3", "2⁻³"), ("x^(n+1)", "xⁿ⁺¹"),
            ("10^{-5} m/s^2", "10⁻⁵ m/s²"), ("x squared", "x²"), ("y cubed", "y³"),
            ("3 to the power of 4", "3⁴"), ("square root of 8", "√8"),
            ("The square root of x squared is |x|.", "√(x²) is |x|."),
            ("1.5 x 10^-3", "1.5 × 10⁻³"), ("2 * sqrt(3)", "2 × √3"),
            ("pi * r^2", "π × r²"), ("a *b* value", "a *b* value"),
            ("x^2.5", "x^(2.5)"), (#"x^{-\frac{1}{2}}"#, "x^(-1/2)"),
            (#"\(\sqrt{3} + 2^{10}\)"#, "√3 + 2¹⁰"), (#"$\sqrt[3]{27}$"#, "∛27"),
            (#"\[ \boxed{\pi r^2} \]"#, "π r²"), (#"\frac{1}{2} \times 10^{3}"#, "1/2 × 10³"),
            ("**x^2** and **y^3**", "**x²** and **y³**"),
            ("2^3^4", "2^3^4"), ("2 ^ 3 ^ 4", "2 ^ 3 ^ 4"),
            ("sqrt(9", "sqrt(9"), ("Math.sqrt(9)", "Math.sqrt(9)"),
            ("```\nsqrt(9) ** 2\n```", "```\nsqrt(9) ** 2\n```"),
            ("https://example.org/x^2", "https://example.org/x^2"), ("$5 and $10", "$5 and $10")
        ]
        for (input, expected) in notation {
            let display = MathNotation.format(input)
            precondition(display == expected, "Unexpected formatting of \(input): \(display)")
            precondition(MathNotation.format(display) == display, "Formatting changed on second pass: \(display)")
        }
        let math = reply("The answer is **sqrt(2) + x^2**.\n\nUse 3^-2 and sqrt(25).")
        precondition(title(math) == "√2 + x²" && math.fullText == "√2 + x²\n\nUse 3⁻² and √25.")
        let capture = PracticeAnswer(questionType: .numerical, answer: #"5^{3} + \sqrt{25}"#,
                                     explanation: "Here x^3 = 125 and sqrt(25) = 5.", selectedOptions: [], status: .answered)
        let captured = MenuAnswer(capture: capture)
        precondition(captured.fullText == "5³ + √25\n\nHere x³ = 125 and √25 = 5.")
        precondition(title(captured) == "5³ + √25" && capture.answer == #"5^{3} + \sqrt{25}"#)
        precondition(title(choices(["C. sqrt(8)"])) == "C. √8")
        let multiple = choices(["A. sqrt(2)", "C. 3^2"])
        precondition(title(multiple) == "A, C" && multiple.headline == "A. √2\nC. 3²")
        precondition(title(choices(["sqrt(2)", "x^4"])) == "√2 · x⁴")
        let hint = MenuAnswer(editor: "Start with sqrt(9) or x^2.", mode: .hint)
        precondition(hint.headline == "Start with √9 or x²." && title(hint) == "Hint")
        let state = StudyMenuState.result(math, crop: nil)
        precondition(state.previewTitle(for: math.id) == "√2 + x²")
        let repeated = reply("√2 + x²")
        precondition(repeated.summary == math.summary && state.previewTitle(for: repeated.id) == nil)
        precondition(StudyMenuState.result(hint, crop: nil).previewTitle(for: hint.id) == nil)
        precondition(StudyMenuState.result(multiple, crop: nil).previewTitle(for: multiple.id) == "A, C")
        precondition(StudyMenuState.idle.previewTitle(for: math.id) == nil)
        precondition(StudyMenuState.working("Reading", selecting: true).previewTitle(for: math.id) == nil)
        let longAnswer = reply(String(repeating: "long answer ", count: 100))
        let shortened = StudyMenuState.result(longAnswer, crop: nil).previewTitle(for: longAnswer.id)
        precondition(shortened?.count == 181 && shortened?.last == "…")
        let fractional = reply(#"x^{\frac{1}{2}} + y^2.5"#)
        precondition(fractional.headline == "x^(1/2) + y^(2.5)")
        let native = MathNotation.statusText(title(fractional), font: font)!
        precondition(native.string == "x1/2 + y2.5")
        for i in [1, 3, 8, 10] {
            precondition((native.attribute(.baselineOffset, at: i, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0 > 0)
        }
        let rich = MathNotation.richText(fractional.headline, size: 24)
        precondition(String(rich.characters) == native.string)
        precondition(rich.runs.filter { ($0.swiftUI.baselineOffset ?? 0) > 0 }.count == 2)
        print("Math notation checks passed for menu titles, answers, hints, explanations and copied text.")
        precondition(title(reply("3.14 kg\n\nApproximate.")) == "3.14 kg")
        precondition(title(MenuAnswer(editor: "Start with 1 + 2", mode: .hint)) == "Hint")
        precondition(title(choices(["C. Wind"])) == "C. Wind")
        precondition(title(choices(["A. Wind", "(C) Water", "D: Sun"])) == "A, C, D")
        precondition(title(choices(["Air", "Water"])) == "Air · Water")
        precondition(title(choices(["A. 4", "Baking"])) != "A, B")
        precondition(title(choices(["D.\tRed\u{202E}  light"])) == "D. Red light")
        for value in ["This is a much longer answer that needs room to read.", String(repeating: "龍", count: 80),
                      String(repeating: "🧑🏽‍🔬", count: 40), String(repeating: "z", count: 25_000)] {
            let answer = reply(value)
            let status = StudyMenuState.result(answer, crop: nil).status
            let visible = title(answer)
            precondition(visible.hasSuffix("…") && value.hasPrefix(String(visible.dropLast())))
            precondition(status.description.count < 240 && answer.headline.hasPrefix(String(visible.dropLast())))
        }
        let image = ImportedQuestionImage(text: "practice", jpeg: Data())
        let states: [StudyMenuState] = [.idle, .working("Reading", selecting: false),
                                       .failure("Issue", permission: true, plan: nil), .needsContext("Try again", image)]
        for state in states {
            precondition(state.status.title(font: font).isEmpty)
        }
        print("Menu checks passed for arithmetic, choices, editor replies, hints, Unicode, width limits and non-answer states.")
    }
}
