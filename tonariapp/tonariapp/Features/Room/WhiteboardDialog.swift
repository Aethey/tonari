import SwiftUI

struct WhiteboardDialog<Icon: View, Content: View>: View {
    let title: String
    let accessibilityTitle: String
    let dismiss: () -> Void
    @ViewBuilder let icon: Icon
    @ViewBuilder let content: Content
    @Environment(\.appStrings) private var strings

    private let ink = WhiteboardSketch.ink

    var body: some View {
        GeometryReader { area in
            ZStack {
                Button(action: dismiss) {
                    Color.black.opacity(0.43)
                        .contentShape(Rectangle())
                        .ignoresSafeArea()
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
                panel
                    .frame(
                        width: max(1, min(440, area.size.width - 28)),
                        height: max(1, min(464, area.size.height - 24))
                    )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            ScrollView {
                content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 6)
            }
        }
        .padding(16)
        .foregroundStyle(ink)
        .background {
            RoundedRectangle(cornerRadius: 14)
                .fill(WhiteboardSketch.enamel)
                .shadow(color: .black.opacity(0.30), radius: 16, y: 8)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(ink.opacity(0.16), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(accessibilityTitle))
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { dismiss() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 9) {
                icon.frame(width: 27, height: 27)
                Text(title)
                    .font(WhiteboardSketch.handwritten(title, size: 25, relativeTo: .title3, language: strings.language))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(strings.text("common.close")))
            }
            Canvas { context, size in
                let mark = RoomDrawing(context: context)
                let p = RoomDrawing.point
                mark.line([p(1, 3), p(size.width * 0.45, 1.8), p(size.width - 1, 2.5)], ink, width: 1.6)
                mark.line([p(5, 5.5), p(size.width * 0.68, 4.8)], ink.opacity(0.58), width: 1.2)
            }
            .frame(width: 94, height: 7)
            .accessibilityHidden(true)
        }
    }
}
