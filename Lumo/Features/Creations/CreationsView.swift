import SwiftData
import SwiftUI

/// Creations tab: In progress (tap → Generating), Ready (new results; tap → Result, which marks them seen) and
/// History (everything else, newest first). Swipe left on Ready / History to delete (Undo toast for 5s);
/// "Clear all" removes Ready and History. Empty: a prompt to browse looks.
struct CreationsView: View {
    @Binding var path: [AppRoute]

    @Environment(JobStore.self) private var jobs
    @Environment(AppRouter.self) private var router
    @Environment(CreditStore.self) private var credits
    @Environment(BackendSession.self) private var backend
    @Environment(AIConsent.self) private var consent
    @Environment(\.openURL) private var openURL
    @Query(sort: \Creation.createdAt, order: .reverse) private var creations: [Creation]

    @State private var toast: ToastMessage?
    @State private var isShowingClear = DebugLaunch.flag("clearSheet")
    @State private var purchaseRoute: PurchaseRoute?
    /// The failed creation to retry after a purchase from the credit gate.
    @State private var retryAfterPurchase: Creation?
    /// Ready cards whose Save to Photos is running (a second tap is ignored).
    @State private var saving: Set<UUID> = []
    @State private var savedTrigger = 0

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if creations.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .background(LumoColor.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: AppRoute.self) { route in
                AppDestination(route: route)
            }
        }
        .tint(LumoColor.textPrimary)
        .lumoToast($toast, duration: 2.5)   // with an action: 5s
        .sensoryFeedback(.success, trigger: savedTrigger)
        .sheet(isPresented: $isShowingClear) {
            ClearCreationsSheet(onClear: {
                jobs.clearAll()
                isShowingClear = false
            }, onCancel: { isShowingClear = false })
        }
        .purchaseFlow($purchaseRoute) { purchased in
            let creation = retryAfterPurchase
            retryAfterPurchase = nil
            if purchased, credits.canAfford, let creation { retry(creation) }
        }
    }

    private func items(_ section: Creation.Section) -> [Creation] {
        creations.filter { $0.section == section }
    }

    private var hasClearable: Bool {
        creations.contains { !$0.isInProgress }
    }

    // MARK: List

    private var list: some View {
        List {
            header
                .listRowInsets(EdgeInsets(top: 12, leading: LumoSpacing.textMargin, bottom: 8, trailing: LumoSpacing.cardMargin))
                .plainRow()
            section(.inProgress, title: "In progress")
            section(.ready, title: "Ready to save")
            section(.history, title: "History")
            if hasClearable {
                Text("Your creations are saved on this phone. Swipe left on any item to delete it.")
                    .lumoStyle(.body)
                    .foregroundStyle(LumoColor.textTertiary)
                    .listRowInsets(EdgeInsets(top: 16, leading: LumoSpacing.textMargin, bottom: 8, trailing: LumoSpacing.textMargin))
                    .plainRow()
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
        .contentMargins(.bottom, 120, for: .scrollContent)
        .environment(\.defaultMinListRowHeight, 1)
        .accessibilityIdentifier("creations.list")
    }

    private var header: some View {
        Text("Creations")
            .lumoStyle(.display)
            .foregroundStyle(LumoColor.textPrimary)
            .frame(maxWidth: .infinity, minHeight: LumoMetrics.minTapTarget, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    /// "Clear all" sits on the History header (on Ready's when there is no history yet).
    private var clearAllSection: Creation.Section {
        items(.history).isEmpty ? .ready : .history
    }

    private var clearAllButton: some View {
        Button("Clear all") { isShowingClear = true }
            .buttonStyle(.plain)
            .lumoStyle(.callout)
            .foregroundStyle(LumoColor.destructiveText)
            .frame(minHeight: LumoMetrics.minTapTarget)
            .contentShape(Rectangle())
            .accessibilityIdentifier("creations.clearAll")
    }

    @ViewBuilder
    private func section(_ section: Creation.Section, title: String) -> some View {
        let items = items(section)
        if !items.isEmpty {
            HStack {
                SectionHeader(title)
                    .accessibilityIdentifier("creations.section.\(section.rawValue)")
                if hasClearable, section == clearAllSection { clearAllButton }
            }
            .frame(minHeight: LumoMetrics.minTapTarget)
            .listRowInsets(EdgeInsets(top: 10, leading: LumoSpacing.textMargin, bottom: 2, trailing: LumoSpacing.textMargin))
            .plainRow()
            ForEach(Array(items.enumerated()), id: \.element.id) { index, creation in
                let grouped = section == .history
                row(creation, section: section, grouped: grouped)
                    .background {
                        if grouped { GroupedRowBackground(index: index, count: items.count) }
                    }
                    .listRowInsets(EdgeInsets(
                        top: grouped ? 0 : 5, leading: LumoSpacing.cardMargin,
                        bottom: grouped ? 0 : 5, trailing: LumoSpacing.cardMargin
                    ))
                    .plainRow()
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if section != .inProgress {
                            Button(role: .destructive) { delete(creation) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .tint(LumoColor.destructive)
                            .accessibilityIdentifier("creation.delete")
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private func row(_ creation: Creation, section: Creation.Section, grouped: Bool) -> some View {
        let canSave = section == .ready && jobs.files.exists(creation.afterPath)
        let card = CreationCard(
            creation: creation,
            onRetry: creation.status == .failed ? { retry(creation) } : nil,
            onSave: canSave ? { save(creation) } : nil,
            isSaving: saving.contains(creation.id),
            grouped: grouped
        )
        // The whole row takes taps: with a custom button style only drawn pixels would, and grouped rows draw no
        // background of their own (it's the row background, outside the button).
        .contentShape(Rectangle())
        Group {
            if creation.status == .failed {
                card.accessibilityElement(children: .contain)
            } else if canSave {
                // Its own Save button inside: the card opens Result on a tap instead of being one big button.
                card
                    .contentShape(Rectangle())
                    .onTapGesture { path.append(.job(creation.id)) }
                    .accessibilityElement(children: .contain)
                    .accessibilityAction { path.append(.job(creation.id)) }
            } else if jobs.downloadFailures[creation.id] != nil, creation.afterPath == nil {
                // "Couldn't save · tap to retry" / "connect to save": a tap starts a new round here.
                Button { jobs.retryDownload(creation.id) } label: { card }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Tries to save the result again")
            } else {
                Button { path.append(.job(creation.id)) } label: { card }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityElement(children: .combine)
            }
        }
        .accessibilityIdentifier("creation.\(section.rawValue)")
        .accessibilityValue(accessibilityState(creation))
    }

    private func accessibilityState(_ creation: Creation) -> String {
        var parts = [creation.isWaitingForSlot ? "waiting" : creation.status.rawValue]
        if creation.savedToPhotos { parts.append("saved") }
        switch creation.thumbnail(in: jobs.files) {
        case .after: break
        case .before: parts.append("original only")
        case .none: parts.append("history only")
        }
        return parts.joined(separator: ", ")
    }

    // MARK: Empty

    private var emptyState: some View {
        VStack(spacing: 18) {
            Text("Creations")
                .lumoStyle(.display)
                .foregroundStyle(LumoColor.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, LumoSpacing.textMargin)
                .padding(.top, 12)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(LumoColor.textTertiary)
                .frame(width: 96, height: 96)
                .glassBackground(in: Circle())
            Text("Your AI creations will appear here")
                .lumoStyle(.headline)
                .foregroundStyle(LumoColor.textPrimary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("creations.empty")
            PrimaryButton(title: "Browse looks", systemImage: "sparkles", fullWidth: false) {
                router.backToLooks()
            }
            .accessibilityIdentifier("creations.browse")
            Spacer()
            Spacer()
        }
        .padding(.bottom, 100)
    }

    // MARK: Actions

    private func delete(_ creation: Creation) {
        let id = creation.id
        guard jobs.delete(id) else { return }
        toast = ToastMessage(text: "Deleted", systemImage: "trash", actionTitle: "Undo") { [jobs] in
            jobs.undoDelete(id)
            toast = nil
        }
    }

    private func save(_ creation: Creation) {
        let id = creation.id
        guard !saving.contains(id) else { return }
        saving.insert(id)
        Task {
            defer { saving.remove(id) }
            guard let outcome = await CreationPhotoSave.save(creation, jobs: jobs, openURL: openURL) else { return }
            if outcome.saved { savedTrigger += 1 }
            toast = outcome.toast
        }
    }

    private func retry(_ creation: Creation) {
        guard consent.isGiven else { return consent.whenGiven { retry(creation) } }
        guard backend.canUseAI else { return backend.whenConnected(toast: $toast) { retry(creation) } }
        guard credits.canAfford else { return gate(retrying: creation) }
        do {
            if let id = try jobs.regenerate(creation.id) {
                path.append(.job(id))
            } else {
                toast = .originalMissing
            }
        } catch GenerationError.queueFull {
            toast = .tooManyInProgress
        } catch {
            gate(retrying: creation)
        }
    }

    private func gate(retrying creation: Creation) {
        retryAfterPurchase = creation
        purchaseRoute = credits.gateRoute
    }
}

private extension View {
    /// A list row without the list's own background or separators (the cards bring the glass).
    func plainRow() -> some View {
        listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

#if DEBUG
#Preview {
    CreationsView(path: .constant([]))
        .previewStores()
}
#endif
