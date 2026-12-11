import SwiftUI

/// The question after a category is set: "Tag the 7 other Blue Bottle
/// transactions as Food & Drink too?" — yes and future ones / only future
/// ones / just this one.
struct LearningPromptCard: View {
    let suggestion: CategorySuggestion
    let categoryName: String
    let answer: (CategoryLearningChoice) -> Void

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Text(question).font(F.medium(15.5)).foregroundStyle(T.paper)
                    .fixedSize(horizontal: false, vertical: true)
                if suggestion.userDecidedCount > 0 {
                    Text(decidedNote).font(F.body(12)).foregroundStyle(T.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                buttons
            }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    @ViewBuilder
    private var buttons: some View {
        if suggestion.otherCount > 0 {
            PillButton(title: "Yes, and future ones", systemImage: "checkmark", role: .primary) { answer(.ruleAndExisting) }
            PillButton(title: "Only future ones") { answer(.ruleOnly) }
        } else {
            PillButton(title: "Yes, future ones", systemImage: "checkmark", role: .primary) { answer(.ruleOnly) }
        }
        PillButton(title: "Just this one") { answer(.justThisOne) }
    }

    private var question: String {
        let n = suggestion.otherCount
        let payee = suggestion.displayName
        switch n {
        case 0: return "Always put \(payee) in \(categoryName)?"
        case 1: return "Tag the other \(payee) transaction as \(categoryName) too?"
        default: return "Tag the \(n) other \(payee) transactions as \(categoryName) too?"
        }
    }

    private var decidedNote: String {
        let n = suggestion.userDecidedCount
        return n == 1
            ? "1 you put in another category stays as it is."
            : "\(n) you put in other categories stay as they are."
    }
}

/// "Suggested · tap to confirm or change" over the picker, when the category
/// is only the auto-categoriser's estimate.
struct SuggestedCategoryBanner: View {
    let categoryName: String
    let confirm: () -> Void

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(T.brass)
                    Text("Suggested · tap to confirm or change").font(F.body(12.5)).foregroundStyle(T.brass)
                }
                Text(categoryName).font(F.display(20)).foregroundStyle(T.paper)
                Text("budgetr guessed this from the merchant's name. Pick another category below if it's wrong.")
                    .font(F.body(12)).foregroundStyle(T.muted)
                    .fixedSize(horizontal: false, vertical: true)
                PillButton(title: "Confirm \(categoryName)", systemImage: "checkmark", role: .primary, action: confirm)
            }
        }
    }
}
