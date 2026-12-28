import SwiftUI

/// The reading position: the heading being read, the sentence counter and time
/// left, and a slider to jump anywhere, with section marks under the track and a
/// preview of the sentence you'll land on while dragging. The Android app's
/// ReadingScrubber.
struct Scrubber: View {
    @EnvironmentObject private var model: AppModel
    @State private var dragging: Double?

    var body: some View {
        let n = model.narrator
        if n.hasPage && n.isReading(model.page.url) && n.display.count > 1 {
            let count = n.display.count
            let shown = Int(dragging ?? Double(n.index))
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    // The heading being read is also the way to the list of them.
                    Button {
                        if model.isWide {
                            model.paneTab = .contents
                            model.paneHidden = false
                        } else {
                            model.showLibrary = false
                            model.showContents = true
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(n.sectionTitle(at: shown) ?? n.title)
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                            if !n.sectionStarts.isEmpty {
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(n.sectionStarts.isEmpty)
                    .accessibilityHint(L("panel_contents"))
                    Spacer(minLength: 8)
                    // A set sleep timer shows where the eye already is; a tap
                    // takes it off.
                    if n.sleep != .off {
                        Button { n.setSleep(.off) } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "moon.zzz.fill")
                                if let minutes = n.sleepMinutesLeft {
                                    Text(verbatim: "\(minutes)").monospacedDigit()
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.18), in: .capsule)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(sleepStatus(n) ?? I("sleep_timer"))
                        .accessibilityHint(I("sleep_off"))
                    }
                    // Beside the counter, not under the track: the section marks
                    // are there.
                    Text(L("sentence_counter", shown + 1, count) + " · " +
                         timeLeftText(ms: Int64(Double(n.remainingMs(from: shown)) / max(0.1, model.store.speechRate))))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
                if dragging != nil, shown < count {
                    Text(n.display[shown])
                        .font(.caption)
                        .lineLimit(2)
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                }
                ZStack(alignment: .bottom) {
                    SectionMarks(starts: n.sectionStarts, count: count)
                        .frame(height: 6)
                        .offset(y: 8)
                    Slider(
                        value: Binding(get: { dragging ?? Double(n.index) }, set: { dragging = $0 }),
                        in: 0...Double(count - 1),
                        step: 1,
                        onEditingChanged: { editing in
                            if !editing, let d = dragging {
                                model.seek(to: Int(d))
                                dragging = nil
                            }
                        }
                    )
                    .accessibilityLabel(L("sentence_counter", shown + 1, count))
                }
                .padding(.bottom, 6)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
            .animation(.easeOut(duration: 0.15), value: dragging != nil)
        }
    }
}

/// A dot where each section starts, under the slider's track.
private struct SectionMarks: View {
    let starts: [Int]
    let count: Int

    var body: some View {
        Canvas { ctx, size in
            guard count > 1 else { return }
            // The slider's track runs between the thumb's centres at either end.
            let inset: CGFloat = 12
            let width = size.width - inset * 2
            for s in starts {
                let x = inset + width * CGFloat(s) / CGFloat(count - 1)
                ctx.fill(Path(ellipseIn: CGRect(x: x - 2, y: size.height / 2 - 2, width: 4, height: 4)),
                         with: .color(.secondary))
            }
        }
        .accessibilityHidden(true)
    }
}
