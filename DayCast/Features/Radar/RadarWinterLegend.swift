import SwiftUI

/// Names the winter outlines on the map. Only on screen while one is drawn.
struct RadarWinterLegend: View {
  let entries: [RadarWinterZoneOutline.Drawn]

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(entries) { entry in
        HStack(spacing: 6) {
          Line()
            .stroke(
              Color(hex: entry.style.hex),
              style: StrokeStyle(
                lineWidth: entry.style.width, dash: entry.style.isDashed ? [4, 3] : [])
            )
            .frame(width: 18, height: 4)
          Text(entry.event)
            .font(DesignTokens.Typography.micro())
            .foregroundStyle(DesignTokens.Palette.radarTextSecondary)
            .lineLimit(2)
        }
        // Map lines have no accessibility of their own, so the chip speaks for them.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.accessibilityLabel)
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .background(
      DesignTokens.Palette.cardBackground.opacity(0.94),
      in: RoundedRectangle(cornerRadius: DesignTokens.Radius.small, style: .continuous)
    )
  }

  private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
      Path { path in
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
      }
    }
  }
}
