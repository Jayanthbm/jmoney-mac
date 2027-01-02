import GRDB
import SwiftUI

/// Displays per-table pending upload counts (`sync_status = 1`) and provides a
/// one-click rolling local DB snapshot (`last-good.db`).
struct SyncHealthSheet: View {
    @Environment(SessionStore.self) private var sessionStore
    @Environment(DatabaseService.self) private var database
    @Environment(\.dismiss) private var dismiss

    @State private var summary: SyncHealthService.Summary?
    @State private var errorMessage: String?
    @State private var backupMessage: String?
    @State private var duplicatePayees: [OnDeviceAIService.NearDuplicatePair] = []
    @State private var duplicateCategories: [OnDeviceAIService.NearDuplicatePair] = []
    @State private var isLoading = true

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sync Health & Backup")
                        .font(.headline)
                    Text("Local changes waiting to upload and backup snapshot")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Refresh") { Task { await load() } }
                    .buttonStyle(.bordered)
            }
            .padding(16)

            Divider()

            if isLoading {
                ProgressView("Checking local tables…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                ContentUnavailableView("Couldn't load Sync Health", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
            } else if let summary {
                List {
                    Section {
                        LabeledContent("Total Pending Changes") {
                            Text("\(summary.totalPending)")
                                .monospacedDigit()
                                .fontWeight(.semibold)
                                .foregroundStyle(summary.totalPending > 0 ? Color.orange : Color.green)
                        }
                    }

                    Section("Per Table") {
                        ForEach(summary.tables) { table in
                            LabeledContent(table.label) {
                                Text("\(table.pendingCount) pending")
                                    .monospacedDigit()
                                    .foregroundStyle(table.pendingCount > 0 ? Color.orange : Color.secondary)
                            }
                        }
                    }

                    Section("Local Recovery Snapshot") {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("last-good.db")
                                    .font(.body.weight(.medium))
                                Text(backupStatusText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Save Backup Now") {
                                if database.createPreSyncBackup() != nil {
                                    backupMessage = "Backup updated just now."
                                } else {
                                    backupMessage = "Backup failed."
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                        if let backupMessage {
                            Text(backupMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if OnDeviceAIService.isActive(), (!duplicatePayees.isEmpty || !duplicateCategories.isEmpty) {
                        Section("Near-Duplicate Suggestions (Read-Only)") {
                            ForEach(duplicatePayees) { pair in
                                LabeledContent("Payee") {
                                    Text("\(pair.a) ↔ \(pair.b)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            ForEach(duplicateCategories) { pair in
                                LabeledContent("Category") {
                                    Text("\(pair.a) ↔ \(pair.b)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 440, height: 480)
        .task { await load() }
    }

    private var backupStatusText: String {
        let url = DatabaseService.backupDatabaseURL()
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attrs[.modificationDate] as? Date
        else {
            return "No backup saved yet"
        }
        return "Last saved \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        guard let pool = database.pool, let userId = sessionStore.userId else {
            errorMessage = "Sign in to inspect sync health."
            return
        }
        do {
            summary = try await pool.read { db in
                try SyncHealthService.summary(userId: userId, in: db)
            }
            if OnDeviceAIService.isActive() {
                let (payeeNames, catNames) = try await pool.read { db -> ([String], [String]) in
                    let p = try String.fetchAll(db, sql: "SELECT name FROM payees WHERE user_id = ?", arguments: [userId])
                    let c = try String.fetchAll(db, sql: "SELECT name FROM categories WHERE user_id = ?", arguments: [userId])
                    return (p, c)
                }
                duplicatePayees = OnDeviceAIService.findNearDuplicateNames(payeeNames)
                duplicateCategories = OnDeviceAIService.findNearDuplicateNames(catNames)
            } else {
                duplicatePayees = []
                duplicateCategories = []
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
