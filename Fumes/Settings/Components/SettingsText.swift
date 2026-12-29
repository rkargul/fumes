import SwiftUI

/// Failure line under the control that failed.
///
/// Wraps rather than truncating, because a message that grows with the system
/// text size must never clip. Same house style as `secondaryCaption`.
struct ErrorText: View {
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A caution that is not a failure: something is configured in a way that
/// silently disables behavior the user probably still wants.
struct WarningText: View {
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(.caption)
        .foregroundStyle(.orange)
    }
}
