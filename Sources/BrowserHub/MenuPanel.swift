import AppKit
import BrowserKit
import MenuDesign
import SwiftUI

typealias Palette = DesignTokens.Colors
typealias TypeStyle = DesignTokens.Typography
typealias Space = DesignTokens.Spacing

struct MenuPanel: View {
    let activity: DaemonActivity
    let version: String
    let resize: (CGFloat) -> Void
    let copy = MenuContent(korean: Locale.preferredLanguages.first?.hasPrefix("ko") == true)
    @State private var sessionsOpen = false
    @State private var queueOpen = false
    @State private var summary = ActivitySummary(sessions: [], waiting: 0, writes: [])
    @State private var backendsOpen = false
    @State private var backends: [String] = []

    var body: some View {
        ScrollView {
            VStack(spacing: Space.sm) {
                metrics
                if sessionsOpen {
                    details(summary.sessions, empty: copy.text("No connected sessions", "연결된 세션 없음"))
                }
                if queueOpen {
                    details(summary.writes, empty: copy.text("No pending actions", "대기 중인 작업 없음"))
                }
                metric("browsers", copy.text("Browsers", "브라우저 세션"), "macwindow", backends.count, $backendsOpen)
                if backendsOpen {
                    details(backends, empty: copy.text("No chromium or webkit sessions", "열린 chromium·webkit 세션 없음"))
                }
                ChromePanel(copy: copy)
                PermissionsPanel(copy: copy)
                footer
            }
            .padding(Space.sm + Space.xs)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resize($0) }
        }
        .background(Palette.canvas)
        .foregroundStyle(Palette.textPrimary)
        .font(TypeStyle.body)
        .tint(Palette.accent)
        .buttonStyle(PanelButton())
        .task {
            while !Task.isCancelled {
                let queue = activity.queue.snapshot()
                summary = copy.snapshot(sessions: activity.sessions, holders: queue.holders, queues: queue.queues)
                // The routes may wait for the main thread, so they are read off it.
                let rows = await Task.detached { [activity] in activity.backendSessions() }.value
                backends = copy.backends(rows)
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            }
        }
    }

    private var metrics: some View {
        HStack(spacing: Space.sm) {
            metric("sessions", copy.text("Sessions", "연결된 세션"), "person.2", summary.sessions.count, $sessionsOpen)
            metric("queue", copy.text("Waiting", "쓰기 대기"), "list.bullet", summary.waiting, $queueOpen)
        }
    }

    private func metric(
        _ key: String, _ title: String, _ icon: String, _ count: Int, _ open: Binding<Bool>
    ) -> some View {
        Button {
            open.wrappedValue.toggle()
        } label: {
            HStack(spacing: Space.xs) {
                ViewThatFits(in: .horizontal) {
                    Label(title, systemImage: icon)
                        .labelStyle(MetricLabel())
                        .fixedSize()
                    Text(title).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Text(count.formatted()).font(TypeStyle.display.weight(.semibold)).monospacedDigit().fixedSize()
                Image(systemName: open.wrappedValue ? "chevron.up" : "chevron.down")
                    .font(TypeStyle.caption)
            }
            .font(TypeStyle.body.weight(.medium))
            .panel(inset: Space.sm)
        }
        .accessibilityIdentifier(key)
        .accessibilityLabel("\(title) \(count)")
        .accessibilityValue(open.wrappedValue ? copy.text("Expanded", "펼침") : copy.text("Collapsed", "접힘"))
        .designMotion(trigger: open.wrappedValue)
    }

    private func details(_ rows: [String], empty: String) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            if rows.isEmpty { Text(empty).foregroundStyle(Palette.textSecondary) }
            ForEach(rows.indices, id: \.self) { index in
                if index > 0 { Divider() }
                Text(rows[index]).fixedSize(horizontal: false, vertical: true)
            }
        }
        .panel(inset: Space.md)
    }

    private var footer: some View {
        HStack {
            Text("BrowserHub \(version)")
            Spacer(minLength: Space.xs)
            Button {
                // Use the daemon's process-directed shutdown path so its browsers and socket close first.
                kill(getpid(), SIGTERM)
            } label: {
                HStack {
                    Text(copy.text("Quit BrowserHub", "BrowserHub 종료"))
                    Text("⌘Q").accessibilityHidden(true)
                }
                .padding(Space.xs)
            }
            .keyboardShortcut("q")
            .accessibilityIdentifier("quit")
        }
        .font(TypeStyle.callout)
        .foregroundStyle(Palette.textSecondary)
        .padding(.leading, Space.xs)
    }
}

private struct MetricLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Space.xs) {
            configuration.icon.foregroundStyle(Palette.accent)
            configuration.title
        }
    }
}

extension View {
    func panel(inset: CGFloat) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(inset)
            .background(Palette.surfaceElevated, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.lg))
    }
}

private struct PanelButton: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.md)
                    .fill(Palette.textPrimary.opacity(configuration.isPressed ? 0.15 : hovering ? 0.06 : 0))
                    .allowsHitTesting(false)
            }
            .onHover { hovering = $0 }
    }
}
