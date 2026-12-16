import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject var store: SessionStore

    @State private var showTabsSheet = false
    @State private var showPromptsSheet = false
    @State private var showPreferences = false
    @State private var showNoProxyAlert = false
    @State private var renameTarget: TabSession?
    @State private var renameText = ""
    @State private var labelText = ""
    @State private var pastedOTP = false

    var body: some View {
        let activeCtrl = store.activeController

        VStack(spacing: 0) {
            topTabBar
            progressBar(ctrl: activeCtrl)

            ZStack(alignment: .bottom) {
                WebContainerView(
                    activeWebView: activeCtrl?.webView,
                    backgroundGmailViews: store.backgroundGmailWebViews(excluding: store.selectedTabID)
                )

                VStack(alignment: .trailing, spacing: 8) {
                    HStack {
                        Spacer()
                        VStack(alignment: .trailing, spacing: 8) {
                            if let otp = store.latestMetaOTP {
                                otpBanner(otp: otp)
                                    .transition(.move(edge: .bottom).combined(with: .opacity))
                            }
                            if let activeCtrl {
                                statusCapsule(ctrl: activeCtrl)
                            }
                        }
                    }

                    bottomToolbar(ctrl: activeCtrl)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.78), value: store.latestMetaOTP)
        }
        .sheet(isPresented: $showTabsSheet) {
            TabsManagerSheet(store: store)
        }
        .sheet(isPresented: $showPromptsSheet) {
            PromptsSheetView(store: store)
        }
        .sheet(isPresented: $showPreferences) {
            PreferencesView(store: store)
        }
        .alert("No Proxies Saved", isPresented: $showNoProxyAlert) {
            Button("Add Proxies") { showPreferences = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Add or import a proxy list in Preferences first, or import a backup from your Mac.")
        }
        .alert("Edit Tab", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("Tab name", text: $renameText)
            TextField("Hover label / email", text: $labelText)
            Button("Save") {
                if let t = renameTarget {
                    store.renameTab(id: t.id, newName: renameText, hoverLabel: labelText)
                }
                renameTarget = nil
            }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        }
    }

    private var topTabBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(store.pinnedTabs) { tab in
                        tabPill(tab)
                    }
                    if !store.pinnedTabs.isEmpty && (!store.categories.isEmpty || !store.uncategorizedTabs.isEmpty) {
                        Divider().frame(height: 16)
                    }
                    ForEach(store.categories) { cat in
                        let catTabs = store.tabs(inCategory: cat.id)
                        categoryPill(cat, count: catTabs.count)
                        if !cat.isCollapsed {
                            ForEach(catTabs) { tab in
                                tabPill(tab)
                            }
                        }
                    }
                    ForEach(store.uncategorizedTabs) { tab in
                        tabPill(tab)
                    }
                    Button {
                        _ = store.createTab()
                    } label: {
                        Image(systemName: "plus")
                            .font(.subheadline.weight(.semibold))
                            .padding(6)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .background(.ultraThinMaterial)
            .onChange(of: store.selectedTabID) { _, newID in
                if let newID {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func categoryPill(_ cat: TabCategory, count: Int) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                store.toggleCategoryCollapsed(id: cat.id)
            }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(cat.color.color).frame(width: 7, height: 7)
                Text(cat.name).font(.caption.weight(.semibold))
                if cat.isCollapsed && count > 0 {
                    Text("\(count)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                Image(systemName: cat.isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(cat.color.color)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(cat.color.color.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func tabPill(_ tab: TabSession) -> some View {
        let isSelected = store.selectedTabID == tab.id
        let color = store.displayColor(for: tab)
        Button {
            store.selectTab(id: tab.id)
        } label: {
            HStack(spacing: 5) {
                if tab.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(color)
                } else {
                    Circle().fill(color).frame(width: 7, height: 7)
                }
                Text(tab.displayName)
                    .font(.caption.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isSelected ? Color(.secondarySystemBackground) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.primary.opacity(0.15) : Color.clear, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .id(tab.id)
        .contextMenu {
            Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") { store.togglePin(tabID: tab.id) }
            Button("Rename / Label…") {
                renameText = tab.customName ?? tab.displayName
                labelText = tab.hoverLabel ?? ""
                renameTarget = tab
            }
            Button(tab.isFingerprintShieldEnabled ? "Fingerprint Shield: On" : "Fingerprint Shield: Off") {
                store.toggleFingerprintShield(for: tab.id)
            }
            Menu("Location") {
                ForEach(LocationPreset.allCases, id: \.self) { preset in
                    Button(preset.displayName) { store.updateTabLocation(id: tab.id, preset: preset) }
                }
            }
            Divider()
            Button("Delete Tab", role: .destructive) { store.deleteTab(id: tab.id) }
        }
    }

    @ViewBuilder
    private func progressBar(ctrl: WebTabController?) -> some View {
        if let ctrl, ctrl.isLoading && ctrl.estimatedProgress < 1.0 {
            ProgressView(value: ctrl.estimatedProgress)
                .progressViewStyle(.linear)
                .frame(height: 2)
        } else {
            Divider()
        }
    }

    private func otpBanner(otp: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "key.fill")
                .foregroundStyle(.green)
                .font(.caption)
            Text("Meta OTP")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(otp)
                .font(.subheadline.monospacedDigit().bold())
            Button {
                UIPasteboard.general.string = otp
                store.activeController?.autofillOTP(otp)
                pastedOTP = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    pastedOTP = false
                    store.dismissMetaOTP()
                }
            } label: {
                Label(pastedOTP ? "Pasted" : "Paste", systemImage: pastedOTP ? "checkmark" : "doc.on.clipboard")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
            Button {
                store.dismissMetaOTP()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .liquidGlassCapsule(strokeColor: Color.green.opacity(0.45))
    }

    private func statusCapsule(ctrl: WebTabController) -> some View {
        StatusCapsuleObserverView(ctrl: ctrl, store: store, onNoProxies: { showNoProxyAlert = true })
    }

    private func bottomToolbar(ctrl: WebTabController?) -> some View {
        HStack {
            Button { ctrl?.goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(!(ctrl?.canGoBack ?? false))
            Spacer()
            Button { ctrl?.goForward() } label: { Image(systemName: "chevron.right") }
                .disabled(!(ctrl?.canGoForward ?? false))
            Spacer()
            Button { ctrl?.reloadOrStop() } label: { Image(systemName: (ctrl?.isLoading ?? false) ? "xmark" : "arrow.clockwise") }
            Spacer()
            Button { ctrl?.navigateHome() } label: { Image(systemName: "house") }
            Spacer()
            Button { showTabsSheet = true } label: { Image(systemName: "square.on.square") }
            Spacer()
            Button { showPromptsSheet = true } label: { Image(systemName: "text.quote") }
            Spacer()
            Button { showPreferences = true } label: { Image(systemName: "gearshape") }
        }
        .font(.system(size: 17, weight: .medium))
        .foregroundStyle(.primary)
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .liquidGlassCapsule()
    }
}

private extension View {
    @ViewBuilder
    func liquidGlassCapsule(strokeColor: Color = Color.white.opacity(0.24)) -> some View {
        if #available(iOS 26.0, *) {
            self
                .glassEffect(.regular.interactive(), in: Capsule())
        } else {
            self
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(strokeColor, lineWidth: 0.75))
                .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        }
    }
}

private struct StatusCapsuleObserverView: View {
    @ObservedObject var ctrl: WebTabController
    @ObservedObject var store: SessionStore
    let onNoProxies: () -> Void

    var body: some View {
        let proxyOn = store.selectedTab?.isProxyEnabled ?? false
        let scanning = ctrl.proxyScanMessage != nil

        HStack(spacing: 8) {
            Button {
                ctrl.refreshIPStatus()
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(dotColor(scanning: scanning))
                        .frame(width: 7, height: 7)
                    Text(ipLabelText)
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)

            Divider().frame(height: 12)

            Button {
                if let id = store.selectedTabID, !store.toggleProxy(for: id) {
                    onNoProxies()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: scanning ? "arrow.triangle.2.circlepath" : "network")
                        .font(.caption2.weight(.semibold))
                    Text(scanning ? "Cancel" : (proxyOn ? "Proxy: On" : "Proxy: Off"))
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(scanning ? .orange : (proxyOn ? .blue : .secondary))
            }
            .buttonStyle(.plain)

            if proxyOn && !scanning, let id = store.selectedTabID {
                Divider().frame(height: 12)
                Button { _ = store.switchToNextProxy(for: id, reverse: true) } label: {
                    Image(systemName: "chevron.left").font(.caption2.weight(.semibold))
                }
                .buttonStyle(.plain)
                Button { _ = store.switchToNextProxy(for: id, reverse: false) } label: {
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .liquidGlassCapsule(strokeColor: Color.primary.opacity(0.14))
    }

    private func dotColor(scanning: Bool) -> Color {
        if scanning { return .blue }
        if let st = ctrl.ipStatus {
            if st.isError { return .orange }
            return st.isProxied ? .blue : .red
        }
        return .secondary
    }

    private var ipLabelText: String {
        if let msg = ctrl.proxyScanMessage { return msg }
        if ctrl.isCheckingIP && ctrl.ipStatus == nil { return "Checking IP…" }
        return ctrl.ipStatus?.displayText ?? "Checking IP…"
    }
}
