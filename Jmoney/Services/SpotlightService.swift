import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// Indexes payees, budgets, and recent transactions in macOS Spotlight (`⌘Space`).
enum SpotlightService {
    private static let domainIdentifier = "com.jayanth.jmoney.items"

    static func index(transactions: [Transaction], limit: Int = 200) {
        let items = transactions.prefix(limit).map { tx -> CSSearchableItem in
            let attributes = CSSearchableItemAttributeSet(contentType: .text)
            let title = [tx.categoryName, tx.payeeName]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            attributes.title = title.isEmpty ? "Transaction" : title
            let note = tx.description ?? ""
            attributes.contentDescription = "\(AppFormat.currency(tx.amount)) on \(tx.date)\(note.isEmpty ? "" : " — \(note)")"
            attributes.keywords = [tx.categoryName, tx.payeeName, tx.groupName, tx.description]
                .compactMap { $0 }
                .filter { !$0.isEmpty }

            return CSSearchableItem(
                uniqueIdentifier: "tx:\(tx.id)",
                domainIdentifier: domainIdentifier,
                attributeSet: attributes
            )
        }
        CSSearchableIndex.default().indexSearchableItems(items) { _ in }
    }

    static func clearIndex() {
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainIdentifier]) { _ in }
    }
}
