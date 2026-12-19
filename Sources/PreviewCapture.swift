import AppKit
import ScreenCaptureKit
import Vision

struct PreviewCaptureTarget: Sendable {
    /// The part of the document window on the selected display, in AppKit screen points.
    let frame: CGRect
    let pointer: CGPoint
    let processID: pid_t
    fileprivate let windowFrame: CGRect
    fileprivate let quartzFrame: CGRect
    fileprivate let windowID: CGWindowID
    fileprivate let applicationID: String?

    func pointed(at newPoint: CGPoint) throws -> PreviewCaptureTarget {
        guard frame.contains(newPoint) else { throw PreviewCaptureError.invalidRegion }
        return PreviewCaptureTarget(frame: frame, pointer: newPoint, processID: processID, windowFrame: windowFrame,
                                    quartzFrame: quartzFrame, windowID: windowID, applicationID: applicationID)
    }
}

enum PreviewCaptureError: LocalizedError {
    case permissionRequired
    case documentNotActive
    case windowNotAvailable
    case selectionRequired
    case invalidRegion
    case emptyCapture
    case captureFailed

    var errorDescription: String? {
        switch self {
        case .permissionRequired:
            "Allow Margin Study to record the screen in System Settings, then try again."
        case .documentNotActive:
            "Bring the app with the question to the front and try again."
        case .windowNotAvailable:
            "The window is covered, has moved, or doesn’t allow capture. Point inside a visible, shareable window."
        case .selectionRequired:
            "The question near the pointer wasn’t clear. Select an area that includes the full question, its choices and any diagram."
        case .invalidRegion:
            "Select an area inside the visible window."
        case .emptyCapture:
            "No readable content appeared in that capture. Check that the worksheet is visible and select the full question."
        case .captureFailed:
            "The window couldn’t be captured. Try selecting the question again."
        }
    }
}

enum PreviewCapture {
    @MainActor
    static func supportsApplication(_ application: NSRunningApplication) -> Bool {
        guard application.activationPolicy == .regular, !application.isTerminated,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
        let identifier = application.bundleIdentifier?.lowercased() ?? ""
        let name = application.localizedName?.lowercased().replacingOccurrences(of: " ", with: "") ?? ""
        return !identifier.hasPrefix("com.respondus.") && !identifier.contains("lockdownbrowser") &&
            !name.contains("lockdownbrowser") && !name.contains("safeexambrowser")
    }

    @MainActor
    static func targetForSelection(in application: NSRunningApplication) async throws -> PreviewCaptureTarget {
        for _ in 0..<4 where NSWorkspace.shared.frontmostApplication?.processIdentifier != application.processIdentifier {
            try await Task.sleep(for: .milliseconds(100))
        }
        return try target(in: application, pointer: NSEvent.mouseLocation, requiringPointer: false)
    }

    static func point(_ target: PreviewCaptureTarget) async throws -> ImportedQuestionImage {
        let image = try await screenshot(of: target)
        return try await processInBackground {
            let bounds = PreviewCaptureGeometry.neighborhood(around: target.pointer, in: target.frame)
            let tile = try cropImage(image, to: bounds, in: target.windowFrame)
            return try readQuestion(in: tile, bounds: bounds, pointer: target.pointer)
        }
    }

    static func region(_ rect: CGRect, in target: PreviewCaptureTarget) async throws -> ImportedQuestionImage {
        let selected = rect.standardized
        guard selected.width >= 24, selected.height >= 24, target.frame.contains(selected) else {
            throw PreviewCaptureError.invalidRegion
        }
        let image = try await screenshot(of: target, region: selected)
        return try await processInBackground {
            let question = try cropImage(image, to: selected, in: target.windowFrame)
            guard hasVisibleContent(question) else { throw PreviewCaptureError.emptyCapture }
            return try QuestionImage.read(crop: question)
        }
    }

    @MainActor
    static func target(in application: NSRunningApplication, pointer: CGPoint,
                       requiringPointer: Bool) throws -> PreviewCaptureTarget {
        guard let active = NSWorkspace.shared.frontmostApplication,
              active.processIdentifier == application.processIdentifier,
              active.bundleIdentifier == application.bundleIdentifier,
              supportsApplication(active) else {
            throw PreviewCaptureError.documentNotActive
        }
        guard CGPreflightScreenCaptureAccess() else { throw PreviewCaptureError.permissionRequired }
        let screens = NSScreen.screens
        guard let primaryTop = screens.first?.frame.maxY else { throw PreviewCaptureError.windowNotAvailable }
        let quartzPointer = CGPoint(x: pointer.x, y: primaryTop - pointer.y)
        let windows = displayedWindows()
        let underPointer = windows.first { $0.frame.contains(quartzPointer) }
        let frontWindow = windows.first { $0.owner == active.processIdentifier }
        let usePointer = requiringPointer || underPointer?.owner == active.processIdentifier
        let ownedWindow = usePointer ? underPointer : frontWindow
        guard let window = ownedWindow, window.owner == active.processIdentifier, window.isShareable else {
            throw PreviewCaptureError.windowNotAvailable
        }
        let frame = PreviewCaptureGeometry.appKitFrame(for: window.frame, primaryTop: primaryTop)
        // Prefer the display containing the pointer, then the display showing most of the window.
        let onPointerDisplay = screens.first { $0.frame.contains(pointer) && $0.frame.intersects(frame) }
        let screen = onPointerDisplay ?? screens.max {
            PreviewCaptureGeometry.area($0.frame.intersection(frame)) <
            PreviewCaptureGeometry.area($1.frame.intersection(frame))
        }
        guard let screen else { throw PreviewCaptureError.windowNotAvailable }
        let visible = frame.intersection(screen.frame)
        guard !visible.isNull, visible.width >= 48, visible.height >= 48 else {
            throw PreviewCaptureError.windowNotAvailable
        }
        if requiringPointer && !visible.contains(pointer) { throw PreviewCaptureError.invalidRegion }
        let selectionPoint = visible.contains(pointer) ? pointer : CGPoint(x: visible.midX, y: visible.midY)
        return PreviewCaptureTarget(frame: visible, pointer: selectionPoint, processID: window.owner,
                                    windowFrame: frame, quartzFrame: window.frame, windowID: window.id,
                                    applicationID: active.bundleIdentifier)
    }

    @MainActor
    private static func screenshot(of target: PreviewCaptureTarget, region: CGRect? = nil) async throws -> CGImage {
        try checkAvailability(target, region: region)
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            try Task.checkCancellation()
            try checkAvailability(target, region: region)
            guard let window = content.windows.first(where: {
                $0.windowID == target.windowID &&
                (target.applicationID == nil || $0.owningApplication?.bundleIdentifier == target.applicationID) &&
                $0.owningApplication?.processID == target.processID && $0.isOnScreen && $0.windowLayer == 0
            }), PreviewCaptureGeometry.sameFrame(window.frame, target.quartzFrame) else {
                throw PreviewCaptureError.windowNotAvailable
            }

            let filter = SCContentFilter(desktopIndependentWindow: window)
            let extent = filter.contentRect.size
            guard extent.width > 0, extent.height > 0,
                  abs(extent.width - target.windowFrame.width) <= 2,
                  abs(extent.height - target.windowFrame.height) <= 2 else {
                throw PreviewCaptureError.captureFailed
            }
            let scale = min(CGFloat(filter.pointPixelScale), 6144 / max(extent.width, extent.height))
            guard scale > 0 else { throw PreviewCaptureError.captureFailed }
            let config = SCStreamConfiguration()
            config.width = max(1, Int((extent.width * scale).rounded()))
            config.height = max(1, Int((extent.height * scale).rounded()))
            config.ignoreShadowsSingleWindow = true
            config.showsCursor = false
            config.captureResolution = .best
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            try Task.checkCancellation()
            try checkAvailability(target, region: region)
            return image
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as PreviewCaptureError {
            throw error
        } catch {
            if !CGPreflightScreenCaptureAccess() { throw PreviewCaptureError.permissionRequired }
            throw PreviewCaptureError.captureFailed
        }
    }

    @MainActor
    private static func checkAvailability(_ target: PreviewCaptureTarget, region: CGRect?) throws {
        guard let active = NSWorkspace.shared.frontmostApplication,
              active.processIdentifier == target.processID,
              active.bundleIdentifier == target.applicationID,
              supportsApplication(active) else {
            throw PreviewCaptureError.documentNotActive
        }
        guard CGPreflightScreenCaptureAccess() else { throw PreviewCaptureError.permissionRequired }
        let primaryTop = target.quartzFrame.minY + target.windowFrame.maxY
        let quartzPointer = CGPoint(x: target.pointer.x, y: primaryTop - target.pointer.y)
        let quartzRegion = region.map {
            CGRect(x: $0.minX, y: primaryTop - $0.maxY, width: $0.width, height: $0.height)
        }
        let visibleWindow = displayedWindows().first { window in
            if let quartzRegion { return window.frame.intersects(quartzRegion) }
            return window.frame.contains(quartzPointer)
        }
        guard let window = visibleWindow, window.id == target.windowID,
              window.owner == target.processID, window.isShareable,
              PreviewCaptureGeometry.sameFrame(window.frame, target.quartzFrame) else {
            throw PreviewCaptureError.windowNotAvailable
        }
    }

    private struct DisplayedWindow {
        let id: CGWindowID
        let owner: pid_t
        let frame: CGRect
        let isShareable: Bool
    }

    private static func displayedWindows() -> [DisplayedWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let objects = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return objects.compactMap { info in
            guard let layer = info[kCGWindowLayer as String] as? NSNumber, layer.intValue == 0,
                  let id = info[kCGWindowNumber as String] as? NSNumber,
                  let owner = info[kCGWindowOwnerPID as String] as? NSNumber,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width >= 48, frame.height >= 48 else { return nil }
            let sharing = (info[kCGWindowSharingState as String] as? NSNumber)?.intValue
            let isShareable = sharing.map { $0 > 0 } ?? false
            return DisplayedWindow(id: id.uint32Value, owner: owner.int32Value, frame: frame, isShareable: isShareable)
        }
    }

    private static func processInBackground<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let result = try work()
            try Task.checkCancellation()
            return result
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func cropImage(_ image: CGImage, to rect: CGRect, in window: CGRect) throws -> CGImage {
        let pixels = CGSize(width: image.width, height: image.height)
        let area = PreviewCaptureGeometry.imageRectangle(for: rect, in: window, pixels: pixels)
        guard let crop = image.cropping(to: area) else { throw PreviewCaptureError.captureFailed }
        return crop
    }

    static func readQuestion(in image: CGImage, bounds: CGRect, pointer: CGPoint) throws -> ImportedQuestionImage {
        if let line = isolatedLine(in: image, bounds: bounds), line.contains(pointer),
           let strip = try? cropImage(image, to: line, in: bounds),
           let math = try? readTile(strip, bounds: line, pointer: pointer, arithmeticOnly: true) {
            return math
        }
        try Task.checkCancellation()
        return try readTile(image, bounds: bounds, pointer: pointer, arithmeticOnly: false)
    }

    private static func isolatedLine(in image: CGImage, bounds: CGRect) -> CGRect? {
        guard bounds.height >= 350, bounds.width >= 420 else { return nil }
        let width = 256, height = 192
        var samples = [UInt8](repeating: 0, count: width * height)
        return samples.withUnsafeMutableBytes { pixels in
            guard let context = CGContext(data: pixels.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return nil }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let background = Int(pixels[0])
            var first = height, last = -1
            for y in 0..<height {
                let row = y * width
                if (0..<width).contains(where: { abs(Int(pixels[row + $0]) - background) > 5 }) {
                    first = min(first, y)
                    last = y
                    if last - first > 20 { return nil }
                }
            }
            guard first > 1, last >= first, last < height - 2 else { return nil }
            var left = width, right = -1
            for y in first...last {
                let row = y * width
                for x in 0..<width where abs(Int(pixels[row + x]) - background) > 5 {
                    left = min(left, x)
                    right = max(right, x)
                }
            }
            guard left > 1, right >= left, right < width - 2, right - left < width / 2 else { return nil }
            let dx = bounds.width / CGFloat(width), dy = bounds.height / CGFloat(height)
            let ink = CGRect(x: bounds.minX + CGFloat(left) * dx, y: bounds.maxY - CGFloat(last + 1) * dy,
                             width: CGFloat(right + 1 - left) * dx, height: CGFloat(last + 1 - first) * dy)
            return ink.insetBy(dx: -30, dy: -22).integral.intersection(bounds)
        }
    }

    private static func readTile(_ image: CGImage, bounds: CGRect, pointer: CGPoint,
                                 arithmeticOnly: Bool) throws -> ImportedQuestionImage {
        guard hasVisibleContent(image) else { throw PreviewCaptureError.emptyCapture }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.minimumTextHeight = 0.008
        request.automaticallyDetectsLanguage = !arithmeticOnly
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: image)
        do {
            try handler.perform([request])
        } catch {
            try Task.checkCancellation()
            throw PreviewCaptureError.captureFailed
        }
        try Task.checkCancellation()
        let observations: [PreviewCaptureGeometry.Row] = (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return PreviewCaptureGeometry.Row(text: candidate.string, box: observation.boundingBox,
                                              confidence: candidate.confidence)
        }
        let rows = observations.filter(\.isReadable)
        let pointerY = (bounds.maxY - pointer.y) / bounds.height
        let pointerX = (pointer.x - bounds.minX) / bounds.width
        let pixels = CGSize(width: image.width, height: image.height)
        let position = CGPoint(x: pointerX, y: pointerY)
        let arithmetic = PreviewCaptureGeometry.pointedArithmetic(rows: rows, pointer: position,
                                                                  tilePoints: bounds.size, pixels: pixels)
        if arithmeticOnly && arithmetic == nil { throw PreviewCaptureError.selectionRequired }
        let selected = try arithmetic?.rect ?? PreviewCaptureGeometry.questionRectangle(
            rows: rows, pointer: position, tilePoints: bounds.size, pixels: pixels
        )
        guard let question = image.cropping(to: selected), hasVisibleContent(question) else {
            throw PreviewCaptureError.emptyCapture
        }
        let text = arithmetic?.text ?? PreviewCaptureGeometry.recognizedText(in: selected, rows: observations, pixels: pixels)
        return try QuestionImage.read(crop: question, recognizedText: text)
    }

    private static func hasVisibleContent(_ image: CGImage) -> Bool {
        let edge = 32
        let channels = 4
        var rgba = [UInt8](repeating: 0, count: edge * edge * channels)
        return rgba.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: edge, height: edge, bitsPerComponent: 8,
                                          bytesPerRow: edge * channels, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: edge, height: edge))
            let bytes = buffer.bindMemory(to: UInt8.self)
            var minimum = [UInt8](repeating: 255, count: 3)
            var maximum = [UInt8](repeating: 0, count: 3)
            for offset in stride(from: 0, to: bytes.count, by: channels) where bytes[offset + 3] >= 128 {
                for channel in 0..<3 {
                    minimum[channel] = min(minimum[channel], bytes[offset + channel])
                    maximum[channel] = max(maximum[channel], bytes[offset + channel])
                }
            }
            return zip(maximum, minimum).contains { Int($0) - Int($1) >= 8 }
        }
    }
}

enum PreviewCaptureGeometry {
    struct Row {
        let text: String
        let box: CGRect
        var confidence: Float = 1

        var isReadable: Bool { confidence >= 0.35 }
        var top: CGFloat { 1 - box.maxY }
        var bottom: CGFloat { 1 - box.minY }
        var height: CGFloat { box.height }
    }

    static func recognizedText(in crop: CGRect, rows: [Row], pixels: CGSize) -> String? {
        var lines: [String] = []
        for row in rows {
            let frame = CGRect(x: row.box.minX * pixels.width, y: row.top * pixels.height,
                               width: row.box.width * pixels.width, height: row.height * pixels.height)
            guard crop.intersects(frame) else { continue }
            guard row.isReadable, crop.contains(frame) else { return nil }
            lines.append(row.text)
        }
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func appKitFrame(for quartzFrame: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: quartzFrame.minX, y: primaryTop - quartzFrame.maxY,
               width: quartzFrame.width, height: quartzFrame.height)
    }

    static func area(_ rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : rect.width * rect.height
    }

    static func sameFrame(_ first: CGRect, _ second: CGRect) -> Bool {
        abs(first.minX - second.minX) <= 1 && abs(first.minY - second.minY) <= 1 &&
        abs(first.width - second.width) <= 1 && abs(first.height - second.height) <= 1
    }

    static func imageRectangle(for rect: CGRect, in window: CGRect, pixels: CGSize) -> CGRect {
        let scaleX = pixels.width / window.width
        let scaleY = pixels.height / window.height
        let x = (rect.minX - window.minX) * scaleX
        let y = (window.maxY - rect.maxY) * scaleY
        return CGRect(x: x, y: y, width: rect.width * scaleX, height: rect.height * scaleY)
            .integral
            .intersection(CGRect(origin: .zero, size: pixels))
    }

    static func neighborhood(around pointer: CGPoint, in frame: CGRect) -> CGRect {
        let width = min(frame.width, 1100)
        let height = min(frame.height, 860)
        let x = max(frame.minX, min(frame.maxX - width, pointer.x - width * 0.52))
        let y = max(frame.minY, min(frame.maxY - height, pointer.y - height * 0.56))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func pointedArithmetic(rows: [Row], pointer: CGPoint, tilePoints: CGSize,
                                  pixels: CGSize) -> (rect: CGRect, text: String)? {
        let visionPoint = CGPoint(x: pointer.x, y: 1 - pointer.y)
        let horizontalPadding = 8 / tilePoints.width
        let verticalPadding = 4 / tilePoints.height
        let pointed = rows.filter {
            $0.box.insetBy(dx: -horizontalPadding, dy: -verticalPadding).contains(visionPoint)
        }
        guard let anchor = pointed.first else { return nil }
        let line = rows.filter {
            abs($0.box.midY - anchor.box.midY) < min($0.height, anchor.height) * 0.5
        }.sorted { $0.box.minX < $1.box.minX }
        guard let index = line.firstIndex(where: { $0.box == anchor.box }) else { return nil }
        var start = index
        var end = index
        let maxGap = 16 / tilePoints.width
        while start > 0 && line[start].box.minX - line[start - 1].box.maxX <= maxGap { start -= 1 }
        while end + 1 < line.count && line[end + 1].box.minX - line[end].box.maxX <= maxGap { end += 1 }
        let expression = line[start...end].map(\.text).joined(separator: " ")
        guard (try? StudyTutor.capturedArithmeticSolution(to: expression)) != nil else { return nil }
        let box = line[start...end].reduce(CGRect.null) { $0.union($1.box) }
        guard box.minX > 0, box.maxX < 1, box.minY > 0, box.maxY < 1 else { return nil }
        let padded = box.insetBy(dx: -horizontalPadding, dy: -verticalPadding)
        let crop = CGRect(x: padded.minX * pixels.width, y: (1 - padded.maxY) * pixels.height,
                          width: padded.width * pixels.width, height: padded.height * pixels.height)
        return (crop.integral.intersection(CGRect(origin: .zero, size: pixels)), expression)
    }

    static func questionRectangle(rows: [Row], pointer: CGPoint, tilePoints: CGSize, pixels: CGSize) throws -> CGRect {
        let distinctRows = rows.sorted { $0.top < $1.top }
        var starts: [Row] = []
        for row in distinctRows {
            if isNumberedQuestion(row.text) {
                starts.append(row)
            } else if isUnnumberedQuestion(row.text) {
                if let previous = starts.last, isContinuation(row, of: previous, tilePoints: tilePoints) { continue }
                starts.append(row)
            }
        }
        guard !starts.isEmpty else { throw PreviewCaptureError.selectionRequired }

        let tolerance = 13 / tilePoints.height
        var best: (index: Int, score: CGFloat)?
        var runnerUp: CGFloat?
        for (index, row) in starts.enumerated() {
            let following = index + 1 < starts.count ? starts[index + 1].top : 1
            let verticallyClose = pointer.y >= row.top - tolerance && pointer.y <= following + tolerance
            let distance = min(abs(pointer.y - row.top), abs(pointer.y - row.bottom))
            let inBand = verticallyClose && pointer.y - row.top < 480 / tilePoints.height
            guard inBand || distance < 64 / tilePoints.height else { continue }
            let horizontalDistance = max(row.box.minX - pointer.x, pointer.x - row.box.maxX, 0)
            let score = (inBand ? 0 : 65 / tilePoints.height) + distance + horizontalDistance * 0.13
            if let current = best, score >= current.score {
                runnerUp = min(runnerUp ?? score, score)
            } else {
                runnerUp = best?.score
                best = (index, score)
            }
        }
        guard let best, runnerUp.map({ $0 - best.score > tolerance }) ?? true else {
            throw PreviewCaptureError.selectionRequired
        }

        let start = starts[best.index]
        let next = best.index + 1 < starts.count ? starts[best.index + 1] : nil
        let top = max(0, start.top - 10 / tilePoints.height)
        let nextBoundary = next.map { $0.top - 8 / tilePoints.height } ?? 1
        let availableBottom = min(nextBoundary, start.top + 540 / tilePoints.height)
        guard start.top >= 5 / tilePoints.height, availableBottom > start.bottom + tolerance else {
            throw PreviewCaptureError.selectionRequired
        }
        let nearby = distinctRows.filter { $0.bottom >= start.top - 100 / tilePoints.height && $0.top < availableBottom }
        let column = questionColumn(nearby, start: start, pointer: pointer, width: tilePoints.width)
        let body = nearby.filter { $0.top >= start.top - tolerance && column.contains($0.box.midX) }
        let clippedTextTolerance = 5 / tilePoints.width
        guard !body.contains(where: {
            $0.box.minX < clippedTextTolerance || $0.box.maxX > 1 - clippedTextTolerance
        }) else { throw PreviewCaptureError.selectionRequired }
        let endOfText = body.map(\.bottom).max() ?? start.bottom
        guard endOfText <= availableBottom - 3 / tilePoints.height else {
            throw PreviewCaptureError.selectionRequired
        }
        // Keep room for diagrams beside or below the recognized text.
        let bottom = next == nil
            ? min(availableBottom, max(endOfText + 145 / tilePoints.height, pointer.y + 55 / tilePoints.height))
            : availableBottom
        let rect = CGRect(x: column.lowerBound * pixels.width, y: top * pixels.height,
                          width: (column.upperBound - column.lowerBound) * pixels.width, height: (bottom - top) * pixels.height)
        return rect.integral.intersection(CGRect(origin: .zero, size: pixels))
    }

    private static func isContinuation(_ row: Row, of previous: Row, tilePoints: CGSize) -> Bool {
        guard abs(previous.box.minX - row.box.minX) * tilePoints.width < 60 else { return false }
        let gap = (row.top - previous.bottom) * tilePoints.height
        let label = #"(?i)^\s*question\s+\d+\s*[:.)]?\s*$"#
        if gap < 48 && previous.text.range(of: label, options: .regularExpression) != nil { return true }
        return gap < 12 && !previous.text.hasSuffix("?") && !previous.text.hasSuffix("？")
    }

    private static func questionColumn(_ rows: [Row], start: Row, pointer: CGPoint, width: CGFloat) -> ClosedRange<CGFloat> {
        var left: CGFloat = 0
        var right: CGFloat = 1
        var edge: CGFloat = 0
        for row in rows.sorted(by: { $0.box.minX < $1.box.minX }) {
            let gap = row.box.minX - edge
            defer { edge = max(edge, row.box.maxX) }
            guard gap * width >= 56, edge > 0 else { continue }
            let divider = edge + gap / 2
            let sidebarIsLeft = divider < min(start.box.minX, pointer.x)
            guard sidebarIsLeft || divider > max(start.box.maxX, pointer.x) else { continue }
            let sidebar = rows.filter { ($0.box.midX < divider) == sidebarIsLeft }
            guard sidebar.contains(where: { $0.bottom < start.top }),
                  sidebar.contains(where: { $0.bottom > start.bottom }) else { continue }
            if sidebarIsLeft { left = divider } else { right = min(right, divider) }
        }
        return left...right
    }

    private static func isNumberedQuestion(_ text: String) -> Bool {
        let pattern = #"^\s*(?:question\s+[0-9]{1,3}\b|[0-9]{1,3}\s*[.):]\s*[A-Za-z])"#
        return text.range(of: pattern, options: [.caseInsensitive, .regularExpression]) != nil
    }

    private static func isUnnumberedQuestion(_ text: String) -> Bool {
        if text.hasSuffix("?") || text.hasSuffix("？") {
            return text.range(of: #"^\s*(?:\([A-Ha-h]\)|[A-Ha-h][.)])\s+"#, options: .regularExpression) == nil
        }
        let pattern = #"^\s*(?:which|what|where|when|why|how|who|find|choose|select|match|order|calculate|determine|solve|explain|describe|identify|use|estimate|compare|complete|evaluate)\b"#
        return text.range(of: pattern, options: [.caseInsensitive, .regularExpression]) != nil
    }
}
