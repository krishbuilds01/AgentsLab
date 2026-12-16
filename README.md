# AgentsLab

Multi-session isolated browser workspace for **macOS** and **iOS** with per-tab session storage, proxy/tunnel routing, fingerprint protection, OTP detection, prompt drawer, and download management.

## Project Structure

- `MuseAccounts/` — Native macOS AppKit app (Swift Package Manager)
  - `Sources/MuseAccounts/` — Application source (`Models/`, `Services/`, `Views/`, `main.swift`)
  - `Package.swift` — SwiftPM manifest (macOS 14+)
  - `scripts/build_app.sh` — Builds Universal Binary (`arm64` + `x86_64`) `.app` and `.dmg`
- `AgentsLab-iOS/` — Native iOS SwiftUI companion app
  - `AgentsLab/` — Application source (`Models/`, `Services/`, `Views/`, `AgentsLabApp.swift`)
  - `project.yml` & `AgentsLab.xcodeproj/` — Xcode project configuration
  - `scripts/build_ipa.sh` — Builds unsigned `.ipa`

## Building

### macOS (`MuseAccounts`)

```bash
cd MuseAccounts
./scripts/build_app.sh
```

### iOS (`AgentsLab-iOS`)

```bash
cd AgentsLab-iOS
./scripts/build_ipa.sh
```
