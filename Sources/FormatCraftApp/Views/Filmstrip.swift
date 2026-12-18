import SwiftUI
import AVFoundation
import FormatCraftCore

/// 把手放在选区外，极短的片段也有两个独立的拖动区域。
struct Filmstrip: View {
    let asset: AVURLAsset
    let span: ClosedRange<Double>
    let clip: ClipSelection
    let limit: Double
    let current: Double
    let update: (ClipSelection?, Double) -> Void

    @State private var frames = [Int: CGImage]()
    @State private var drag: (initial: ClipSelection, edit: ClipSelection.Edit?)?
    private let grip: CGFloat = 17
    private let count = 10
    private var seconds: Double { span.upperBound - span.lowerBound }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 2 * grip)
            let start = grip + width * (clip.start - span.lowerBound) / seconds
            let end = grip + width * (clip.upperBound(duration: span.upperBound) - span.lowerBound) / seconds
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { index in
                        ZStack {
                            Color(white: index.isMultiple(of: 2) ? 0.20 : 0.26)
                            if let frame = frames[index] {
                                Image(decorative: frame, scale: 1)
                                    .resizable().scaledToFill()
                            }
                        }
                        .frame(width: width / CGFloat(count), height: 44).clipped()
                    }
                }.offset(x: grip)
                Rectangle().fill(.black.opacity(0.59)).frame(width: max(0, start - grip), height: 44).offset(x: grip)
                Rectangle().fill(.black.opacity(0.59)).frame(width: max(0, grip + width - end), height: 44).offset(x: end)
                Rectangle().strokeBorder(Color.accentGreen, lineWidth: 2)
                    .frame(width: max(1, end - start), height: 48).offset(x: start)
                handle(left: true).offset(x: start - grip)
                handle(left: false).offset(x: end)
                if span.contains(current) {
                    Capsule().fill(.white).frame(width: 2.5, height: 48)
                        .shadow(color: .black.opacity(0.85), radius: 1.5)
                        .offset(x: grip + width * (current - span.lowerBound) / seconds - 1.25)
                }
            }
            .frame(width: proxy.size.width, height: 50, alignment: .leading)
            .clipped()
            .contentShape(Rectangle())
            .gesture(gesture(width: width, start: start, end: end))
            .help("拖动两端调整范围，拖动选区整体移动，点击画面定位")
        }
        .task(id: span) {
            frames.removeAll()
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 200, height: 200)
            let tolerance = CMTime(seconds: seconds / Double(count * 2), preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance
            for index in 0..<count {
                let time = span.lowerBound + seconds * (Double(index) + 0.5) / Double(count)
                let result = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600))
                guard !Task.isCancelled else { return }
                frames[index] = result?.image
            }
        }
    }

    private func handle(left: Bool) -> some View {
        Image(systemName: left ? "chevron.left" : "chevron.right")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: grip, height: 48)
            .background(Color.accentGreen, in: UnevenRoundedRectangle(
                topLeadingRadius: left ? 6 : 0, bottomLeadingRadius: left ? 6 : 0,
                bottomTrailingRadius: left ? 0 : 6, topTrailingRadius: left ? 0 : 6))
    }

    private func gesture(width: CGFloat, start: CGFloat, end: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if drag == nil {
                    let x = value.startLocation.x
                    let edit: ClipSelection.Edit?
                    if x >= start - grip && x <= start { edit = .start }
                    else if x >= end && x <= end + grip { edit = .end }
                    else if x > start && x < end { edit = .move }
                    else { edit = nil }
                    drag = (clip, edit)
                }
                guard let drag else { return }
                let time = span.lowerBound + seconds * min(1, max(0, (value.location.x - grip) / width))
                guard let edit = drag.edit else { update(nil, time); return }
                if edit == .move && abs(value.translation.width) < 2 {
                    update(nil, time)
                    return
                }
                let base = edit == .end ? drag.initial.upperBound(duration: span.upperBound) : drag.initial.start
                let proposed = max(span.lowerBound, base + seconds * value.translation.width / width)
                let next = drag.initial.editing(edit, value: proposed, duration: span.upperBound, limit: limit)
                update(next, edit == .end ? next.upperBound(duration: span.upperBound) : next.start)
            }
            .onEnded { _ in drag = nil }
    }
}
