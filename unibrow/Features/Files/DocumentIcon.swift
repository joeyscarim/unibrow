import SwiftUI

/// A plain white page with a folded top-right corner, for files without a thumbnail.
struct DocumentIcon: View {
    /// Height of the page; the width follows a sheet-of-paper ratio.
    let height: CGFloat

    var body: some View {
        let width = height * 0.74
        let fold = width * 0.36
        let radius = height * 0.05

        ZStack(alignment: .topTrailing) {
            PageShape(fold: fold, cornerRadius: radius)
                .fill(Color(white: 0.97))

            FoldShape(fold: fold, cornerRadius: radius)
                .fill(Color(white: 0.82))
                .frame(width: fold, height: fold)
        }
        .frame(width: width, height: height)
        .compositingGroup()
        .shadow(color: .black.opacity(0.15), radius: height * 0.02, y: height * 0.01)
        .accessibilityHidden(true)
    }
}

/// The page outline: rounded corners, with the top-right corner cut off diagonally.
private struct PageShape: Shape {
    let fold: CGFloat
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = cornerRadius
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - fold, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + fold))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// The folded-over flap: a triangle in the cut corner, rounded where it meets the page.
private struct FoldShape: Shape {
    let fold: CGFloat
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = cornerRadius
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

#Preview {
    HStack(spacing: 30) {
        DocumentIcon(height: 76)
        DocumentIcon(height: 34)
    }
    .padding(40)
    .background(Color.black)
}
