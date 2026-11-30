import SwiftUI
import VoxOSCore

struct ProBadge: View {
    var body: some View {
        Text("PRO")
            .font(.app(size: 10, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(AppTheme.Status.infoStrong.opacity(0.80))
            )
    }
}

#Preview {
    ProBadge()
}
