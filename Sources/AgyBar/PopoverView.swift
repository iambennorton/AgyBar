import AgyBarCore
import SwiftUI

struct PopoverView: View {
    let store: UsageStore
    @State private var binaryPathDraft: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if let errorMessage = store.errorMessage {
                errorBanner(message: errorMessage)
            }

            if let snapshot = store.snapshot {
                quotaGroupsView(snapshot: snapshot)
                    .opacity(store.isStale ? 0.55 : 1.0)
            } else if store.errorMessage == nil {
                loadingState
            }

            if store.showSettings {
                Divider()
                settingsSection
            }

            Divider()
            footer
        }
        .padding(14)
        .frame(width: 320)
        .onAppear {
            binaryPathDraft = store.customBinaryPath
        }
        .onChange(of: store.showSettings) { _, isShown in
            if isShown {
                binaryPathDraft = store.customBinaryPath
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("AgyBar")
                    .font(.headline)

                HStack(spacing: 5) {
                    if store.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                            .frame(width: 12, height: 12)
                        Text("Refreshing…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let snapshot = store.snapshot {
                        Text("Updated \(UsageFormatter.relativeAge(from: snapshot.fetchedAt, to: store.now))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Waiting for data…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            Button {
                store.refreshManual()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.borderless)
            .disabled(store.isRefreshing)
            .help("Refresh quotas")

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    store.showSettings.toggle()
                }
            } label: {
                Image(systemName: "gearshape")
                    .symbolVariant(store.showSettings ? .fill : .none)
                    .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.borderless)
            .help("Settings")
        }
    }

    private func errorBanner(message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.top, 1)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button("Retry") {
                    store.refreshManual()
                }
                .controlSize(.small)
                .disabled(store.isRefreshing)

                if store.rawDiagnosticsText != nil {
                    Button(store.copiedFeedback ? "Copied" : "Copy Raw Output") {
                        store.copyRawOutputToPasteboard()
                    }
                    .controlSize(.small)
                }

                Spacer()

                Button("Binary Path") {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        store.openBinaryPathSettings()
                    }
                }
                .controlSize(.small)
                .buttonStyle(.link)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.30), lineWidth: 1)
        )
    }

    private func quotaGroupsView(snapshot: UsageSnapshot) -> some View {
        let activeGroups = snapshot.groups.filter { !$0.activeBuckets.isEmpty }
        return Group {
            if activeGroups.isEmpty {
                Text("No active quota buckets returned.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(activeGroups) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            groupHeader(for: group)

                            ForEach(group.activeBuckets) { bucket in
                                bucketRow(bucket: bucket)
                            }
                        }
                    }
                }
            }
        }
    }

    private func groupHeader(for group: QuotaGroup) -> some View {
        HStack(alignment: .center, spacing: 5) {
            if let brand = group.brand {
                ModelGroupGlyph(brand: brand)
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
            }
            Text(group.name)
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
        }
        .foregroundStyle(.secondary)
    }

    private func bucketRow(bucket: QuotaBucket) -> some View {
        let pace = bucket.paceAssessment(at: store.now)
        let countdown = bucket.resetCountdown(from: store.now)

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(windowDisplayTitle(bucket.window))
                    .font(.subheadline)
                Spacer()
                Text("\(bucket.remainingPercent)%")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }

            GeometryReader { geometry in
                let width = geometry.size.width
                let fillWidth = max(0, min(width, width * bucket.remainingFraction))

                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.14))
                        .frame(height: 8)

                    if fillWidth > 0 {
                        Capsule(style: .continuous)
                            .fill(Color.primary.opacity(0.82))
                            .frame(width: fillWidth, height: 8)
                    }

                    if let pace {
                        let tickX = max(1, min(width - 1, width * pace.expectedRemainingFraction))
                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                            .fill(Color(nsColor: .windowBackgroundColor))
                            .frame(width: 4, height: 12)
                            .position(x: tickX, y: geometry.size.height / 2)

                        RoundedRectangle(cornerRadius: 0.75, style: .continuous)
                            .fill(Color.primary)
                            .frame(width: 2, height: 12)
                            .position(x: tickX, y: geometry.size.height / 2)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
            }
            .frame(height: 12)

            if countdown != nil || pace != nil {
                HStack {
                    if let countdown {
                        Text("Resets in \(countdown)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let pace {
                        Text(pace.status.rawValue)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func windowDisplayTitle(_ window: QuotaWindow) -> String {
        switch window {
        case .fiveHour:
            return "5-Hour"
        case .weekly:
            return "Weekly"
        case .custom(let raw):
            return raw
        }
    }

    private var loadingState: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Fetching quota usage from agy…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 16)
    }

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Settings")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            VStack(alignment: .leading, spacing: 4) {
                Toggle(
                    "Launch at Login",
                    isOn: Binding(
                        get: { store.launchAtLogin },
                        set: { store.setLaunchAtLogin($0) }
                    )
                )
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.caption)

                if let launchError = store.launchAtLoginError {
                    Text(launchError)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Custom agy binary path")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    TextField("Default PATH lookup", text: $binaryPathDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                        .onSubmit {
                            store.saveCustomBinaryPath(binaryPathDraft)
                        }
                    Button("Apply") {
                        store.saveCustomBinaryPath(binaryPathDraft)
                    }
                    .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Button {
                    store.copyRawOutputToPasteboard()
                } label: {
                    Label(
                        store.copiedFeedback ? "Copied" : "Copy Raw JSON",
                        systemImage: store.copiedFeedback ? "checkmark" : "doc.on.doc"
                    )
                    .font(.caption)
                }
                .controlSize(.small)
                .disabled(store.rawDiagnosticsText == nil)

                Spacer()

                Button("Quit AgyBar") {
                    store.quitApp()
                }
                .controlSize(.small)
            }
        }
    }

    private var footer: some View {
        HStack {
            if store.rawDiagnosticsText != nil {
                Button {
                    store.copyRawOutputToPasteboard()
                } label: {
                    Label(
                        store.copiedFeedback ? "Copied" : "Copy Raw JSON",
                        systemImage: store.copiedFeedback ? "checkmark" : "doc.on.doc"
                    )
                    .font(.caption)
                }
                .buttonStyle(.borderless)
            }

            Spacer()

            Button("Quit") {
                store.quitApp()
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
    }
}
