import SwiftUI

extension Color {
    static let lagoon = Color(red: 0.02, green: 0.45, blue: 0.40)
}

struct Masthead: View {
    let caption: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "arrow.down.to.line.compact")
                .font(.system(size: 24, weight: .bold))
                .frame(width: 50, height: 50)
                .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 4) {
                Text("拾流   StreamPick").font(.title2.bold())
                Text(caption).font(.subheadline).foregroundStyle(.white.opacity(0.84))
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(20)
        .background(LinearGradient(colors: [Color(red: 0.025, green: 0.19, blue: 0.21), .lagoon],
                                   startPoint: .leading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 22))
    }
}
