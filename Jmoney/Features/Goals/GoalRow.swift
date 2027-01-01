import SwiftUI

/// One goal row, mirroring `GoalCard.tsx`.
///
/// The card's information is kept in full, laid out for a desktop list: the logo
/// (or the 🎯 placeholder) and name on one line, a `Saved` / `Target` pair of
/// columns, the progress bar, and the `% Complete` / `left` footer.
struct GoalRow: View {
    let goal: Goal
    let info: GoalService.CardInfo
    var onEdit: (() -> Void)? = nil

    @State private var isHovered = false

    private var accent: Color {
        let pct = info.percentage
        if pct >= 100 { return Color(red: 0.29, green: 0.87, blue: 0.50) } // #4ADE80
        if pct >= 75 { return Color(red: 0.66, green: 0.33, blue: 0.97) }  // #A855F7
        if pct >= 50 { return Color(red: 0.02, green: 0.71, blue: 0.83) }  // #06B6D4
        if pct >= 25 { return Color(red: 0.96, green: 0.62, blue: 0.04) }  // #F59E0B
        return .accentColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            stats
            ProgressBarView(progress: info.progress, color: accent, height: 10)
            footer
            if let savings = GoalService.monthlySavingsInfo(for: goal) {
                HStack(spacing: 4) {
                    Image(systemName: savings.isPastDue ? "exclamationmark.triangle.fill" : "calendar")
                        .font(.caption2)
                    Text(savings.text)
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                }
                .foregroundStyle(savings.isPastDue ? Color.red : Color.secondary)
            }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isHovered ? 0.4 : 0.2),
                            Color.white.opacity(0.05),
                            Color.black.opacity(0.1)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
        .shadow(
            color: isHovered ? Color.black.opacity(0.1) : Color.black.opacity(0.03),
            radius: isHovered ? 12 : 4,
            x: 0,
            y: isHovered ? 6 : 2
        )
        .scaleEffect(isHovered ? 1.008 : 1.0)
        .animation(.spring(response: 0.25, dampingFraction: 0.75), value: isHovered)
        .onHover { hovering in
            isHovered = hovering
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(goal.name). \(info.percentage) percent complete. "
                + "Saved \(AppFormat.currency(goal.currentAmount)) "
                + "of \(AppFormat.currency(goal.goalAmount))."
        )
        .accessibilityValue("\(AppFormat.currency(info.remaining)) left")
    }

    // MARK: - Sections

    private var header: some View {
        HStack(spacing: 10) {
            logo
            Text(goal.name)
                .font(.headline)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let onEdit {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .help("Edit Goal")
            }
        }
    }

    /// `item.logo.startsWith('http')` picks the remote image; anything else —
    /// including an empty string — falls back to the emoji tile.
    @ViewBuilder
    private var logo: some View {
        if let url = remoteLogoURL {
            AsyncImage(url: url) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                placeholderLogo
            }
            .frame(width: 32, height: 32)
            .clipShape(Circle())
        } else {
            placeholderLogo
        }
    }

    private var remoteLogoURL: URL? {
        guard let logo = goal.logo, !logo.isEmpty, logo.hasPrefix("http") else { return nil }
        return URL(string: logo)
    }

    private var placeholderLogo: some View {
        Text("🎯")
            .font(.system(size: 14))
            .frame(width: 32, height: 32)
            .background(Circle().fill(Color(nsColor: .quaternaryLabelColor)))
            .accessibilityHidden(true)
    }

    private var stats: some View {
        VStack(spacing: 2) {
            HStack {
                Text("Saved")
                Spacer(minLength: 8)
                Text("Target")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack {
                Text(AppFormat.currency(goal.currentAmount))
                    .foregroundStyle(.green)
                Spacer(minLength: 8)
                Text(AppFormat.currency(goal.goalAmount))
                    .foregroundStyle(.primary)
            }
            .font(.title3.weight(.semibold))
            .monospacedDigit()
        }
    }

    private var footer: some View {
        HStack {
            Text("\(info.percentage)% Complete")
                .font(.caption.weight(.heavy))
                .foregroundStyle(accent)
                .monospacedDigit()
            if let milestone = milestoneLabel(for: info.percentage) {
                Text(milestone)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(info.isComplete ? .green : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(accent.opacity(0.12), in: Capsule())
            }
            Spacer(minLength: 8)
            Text("\(AppFormat.currency(info.remaining)) left")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }

    private func milestoneLabel(for percentage: Int) -> String? {
        if percentage >= 100 { return "100% 🎉" }
        if percentage >= 75 { return "75% milestone" }
        if percentage >= 50 { return "50% milestone" }
        if percentage >= 25 { return "25% milestone" }
        return nil
    }
}
