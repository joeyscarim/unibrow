import SwiftUI

/// A white page with a folded top-right corner, for files without a thumbnail.
/// Given a file name, it shows the file's type on a colored label, like "PDF"
/// in red or "DOCX" in blue.
struct DocumentIcon: View {
    /// Height of the page; the width follows a sheet-of-paper ratio.
    let height: CGFloat
    /// The file's name, for its type label. nil (or no short extension) shows a plain page.
    var fileName: String? = nil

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

            if let label = DocumentTypeLabel(fileName: fileName) {
                Text(verbatim: label.text)
                    .font(.system(size: height * 0.17, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, height * 0.04)
                    .padding(.vertical, height * 0.02)
                    .frame(maxWidth: width * 0.92)
                    .background(label.color, in: RoundedRectangle(cornerRadius: height * 0.04, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, height * 0.14)
            }
        }
        .frame(width: width, height: height)
        .compositingGroup()
        .shadow(color: .black.opacity(0.15), radius: height * 0.02, y: height * 0.01)
        .accessibilityHidden(true)
    }
}

/// The type label on a document icon: the extension in capitals, colored by
/// kind of file.
private struct DocumentTypeLabel {
    let text: String
    let color: Color

    /// nil for no extension, or one too long to fit (over 4 letters).
    init?(fileName: String?) {
        guard let fileName else { return nil }
        let ext = (fileName as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, ext.count <= 4 else { return nil }
        text = ext.uppercased()
        color = Self.color(for: ext)
    }

    private static func color(for ext: String) -> Color {
        switch ext {
        case "pdf":
            Color(red: 0.86, green: 0.20, blue: 0.18)
        case "doc", "docx", "rtf", "odt":
            Color(red: 0.16, green: 0.38, blue: 0.80)
        case "xls", "xlsx", "csv", "tsv", "ods":
            Color(red: 0.13, green: 0.55, blue: 0.30)
        case "ppt", "pptx", "key", "odp":
            Color(red: 0.88, green: 0.42, blue: 0.13)
        case "mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "ogg", "opus", "caf":
            Color(red: 0.85, green: 0.22, blue: 0.48)
        case "zip", "gz", "tgz", "tar", "rar", "7z", "bz2", "xz", "dmg", "iso", "img":
            Color(red: 0.50, green: 0.42, blue: 0.33)
        case "heic", "heif", "tif", "tiff", "bmp", "svg", "avif", "ico", "raw", "dng", "cr2", "cr3", "nef", "arw":
            Color(red: 0.36, green: 0.33, blue: 0.80)
        default:
            Color(white: 0.45)
        }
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
        DocumentIcon(height: 76, fileName: "Report.pdf")
        DocumentIcon(height: 76, fileName: "Budget.xlsx")
        DocumentIcon(height: 34, fileName: "Notes.docx")
        DocumentIcon(height: 34, fileName: "backup.zip")
    }
    .padding(40)
    .background(Color.black)
}
