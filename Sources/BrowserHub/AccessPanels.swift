import AppKit
import BrowserKit
import MenuDesign
import SwiftUI

struct ChromePanel: View {
    let copy: MenuContent
    @State private var showGuide = false
    @State private var profiles: [Bool]?
    @State private var missingInstaller = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            let connected = profiles?.contains(true) == true && profiles?.contains(false) == false
            let tone = profiles == nil ? Palette.textSecondary : connected ? Palette.success : Palette.warning
            HStack {
                let symbol = connected ? "checkmark.circle" : "exclamationmark.triangle"
                Image(systemName: profiles == nil ? "link" : symbol)
                    .foregroundStyle(tone)
                    .accessibilityHidden(true)
                Text(copy.text("Chrome Extension", "Chrome 확장 프로그램")).font(TypeStyle.headline)
            }
            Text(profiles.map(copy.profiles) ?? copy.text("Checking…", "확인 중…"))
                .foregroundStyle(tone)
                .fontWeight(.semibold)
            actions
            if missingInstaller {
                Text(copy.text("Installer missing. Reinstall BrowserHub.", "설치 파일이 없습니다. BrowserHub를 다시 설치하세요."))
                    .foregroundStyle(Palette.danger)
            }
            if showGuide { guide }
        }
        .panel(inset: Space.md)
        .task {
            while !Task.isCancelled {
                profiles = await Task.detached { ExtensionEngines().profileConnections().map(\.compatible) }.value
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }

    private var actions: some View {
        HStack(spacing: Space.sm) {
            Button {
                guard let installer = Bundle.main.url(forResource: "install-extension", withExtension: "command")
                else { missingInstaller = true; return }
                NSWorkspace.shared.activateFileViewerSelecting([installer])
            } label: {
                Text(copy.text("Show Installer", "설치 파일 보기"))
                    .fontWeight(.semibold)
                    .foregroundStyle(Palette.accentForeground)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Space.sm)
                    .background(Palette.accent, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.md))
            }
            .accessibilityIdentifier("installer")
            guideButton
        }
    }

    private var guideButton: some View {
        Button {
            showGuide.toggle()
        } label: {
            HStack(spacing: Space.xs) {
                Text(showGuide ? copy.text("Collapse", "접기") : copy.text("Setup Guide", "설정 방법"))
                Image(systemName: showGuide ? "chevron.up" : "chevron.right").font(TypeStyle.caption)
            }
            .foregroundStyle(Palette.accent)
            .frame(maxWidth: .infinity)
            .padding(.vertical, Space.sm)
        }
        .accessibilityIdentifier("guide")
        .accessibilityValue(showGuide ? copy.text("Expanded", "펼침") : copy.text("Collapsed", "접힘"))
        .designMotion(trigger: showGuide)
    }

    private var guide: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Text(copy.text(
                "1. Run install-extension.command in Finder to register this app as Chrome’s host.",
                "1. 설치 파일 보기에서 install-extension.command를 실행해 이 앱을 Chrome 호스트로 등록하세요."
            ))
            Text(copy.text(
                "2. Enable Developer mode at chrome://extensions.",
                "2. chrome://extensions에서 개발자 모드를 켜세요."
            ))
            Text(copy.text(
                "3. Reload the extension, or choose Load unpacked and select the folder printed in Terminal.",
                "3. 이미 설치했다면 확장 프로그램을 새로고침하세요. 처음이라면 압축해제된 확장 프로그램 로드를 누르고 터미널에 표시된 폴더를 선택하세요."
            ))
        }
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }
}

struct PermissionsPanel: View {
    let copy: MenuContent
    @State private var input = AXIsProcessTrusted() && CGPreflightPostEventAccess()
    @State private var screen = CGPreflightScreenCaptureAccess()
    @State private var settingsFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Text(copy.text("Apple Events Permissions", "Apple 이벤트 권한"))
                .font(TypeStyle.callout.weight(.medium))
                .padding(.leading, Space.sm)
                .foregroundStyle(Palette.textSecondary)
            VStack(spacing: 0) {
                permission("Accessibility", "lock", copy.text("Accessibility", "손쉬운 사용"), input)
                Divider()
                permission("ScreenCapture", "display", copy.text("Screen Recording", "화면 기록"), screen)
                Divider()
                permission("Automation", "slider.horizontal.3", copy.text("Automation by Browser", "브라우저별 자동화"))
                if settingsFailed {
                    Text(copy.text("Could not open System Settings.", "시스템 설정을 열 수 없습니다."))
                        .foregroundStyle(Palette.danger)
                }
            }
            .panel(inset: Space.xs)
        }
        .padding(.top, Space.xs)
    }

    private func permission(_ key: String, _ icon: String, _ title: String, _ allowed: Bool? = nil) -> some View {
        let state = switch allowed {
        case true: copy.text("Allowed", "허용됨")
        case false: copy.text("Review", "권한 확인")
        default: copy.text("Settings", "설정")
        }
        return Button {
            let prefix = "x-apple.systempreferences:com.apple.preference.security?Privacy_"
            if let url = URL(string: prefix + key) { settingsFailed = !NSWorkspace.shared.open(url) }
        } label: {
            HStack(spacing: Space.sm) {
                Image(systemName: icon).foregroundStyle(Palette.accent)
                Text(title)
                Spacer(minLength: Space.xs)
                HStack(spacing: Space.xs) {
                    if allowed == true { Image(systemName: "checkmark") }
                    Text(state)
                    Image(systemName: "chevron.right").font(TypeStyle.caption)
                }
                .font(TypeStyle.callout)
                .foregroundStyle(allowed == true ? Palette.success : Palette.textSecondary)
            }
            .padding(Space.sm)
        }
        .accessibilityIdentifier(key)
        .accessibilityLabel("\(title) · \(state)")
    }
}
