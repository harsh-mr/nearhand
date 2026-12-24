# Nearhand

**One 100% local Mac assistant & computer-use agent ecosystem — zero cloud, zero bots, zero leaks.**

Built in native Swift for macOS 14+ (with built-in Apple Intelligence support on macOS 26+).

---

## Everything Nearhand (v0.4) Does

1. **Paste Without Copying (`⌃⇧V`) & File Attach**
   - Flight check-in page → pulls your PNR (`K9P4LM`) from Downloads, Calendar, or Chrome Bridge.
   - Address / ID / bank request → pulls from your encrypted Vault (**Touch ID** before paste).
   - Reimbursement or document request → finds and attaches the matching PDF/receipt.
2. **Full Mac Computer Use (Skyfall-Inspired, Safety-Gated)**
   - **Full clickable UI map (`inspect_ui_tree`)** across buttons, tabs, links, fields, and multiple displays — automatically wakes Chrome/Arc/Brave/Electron pages (`AXEnhancedUserInterface` / `AXManualAccessibility`) and restores them on exit.
   - **Mouse & keyboard hands** — `AXPress`-first clicking with `CGEvent` fallback, `AXSelectedText`-first typing, arbitrary shortcuts (`cmd+shift+p`, `return`), and post-action screen-change verification.
   - **Pointing (`"click this"`, `"what am I pointing at?"`)** — instant Accessibility cursor hit-testing without needing a screenshot.
   - **Strict safety gate** — pauses before *Send, Pay, Delete, Submit, Purchase, Merge, Publish*, secrets in typed text, or unapproved apps; hard-blocks password managers and password fields.
3. **Complete Local Agent Ecosystem (`Ecosystem` tab)**
   - **Proactive triggers** — detects flight/receipt PDFs or Zoom/Meet/Teams/Slack activations and offers one-click help (never runs risky actions automatically).
   - **Everyday workflow skills** — 6 built-in skills (*Expense Pack*, *Travel Check-In*, *Morning Focus*, *Privacy Checkup*, *Organize Downloads Preview*, *What Am I Pointing At?*) plus custom JSON skills in `~/.config/nearhand/skills/`.
   - **Safe Downloads Organizer & Apple Shortcuts** — previews filing loose files into `Receipts`, `Travel`, `Screenshots`, `Documents`, and `Archives` with collision safety and one-click **Undo**, plus approval-gated `/usr/bin/shortcuts` execution.
   - **Remembered preferences** — stores reply style, receipt naming format, and per-app Computer Use permissions locally (`~/.config/nearhand/preferences.json`).
4. **Zero-Leak MCP Server & Client Mode**
   - **Server (`nearhand-cli mcp`)** — exposes **9** safe tools to Claude Code, Cursor, or local agents over stdio, automatically redacting secrets and locking Touch ID Vault values.
   - **Client (`Ecosystem` tab)** — connects Nearhand to local MCP servers (GitHub, Notion, Linear, Slack, SQLite) with automatic `SecretLeakGuard` redaction on every tool response.
5. **On-Device AI Brain & Local Semantic Search**
   - Uses **Apple `FoundationModels`** (macOS 26+), optional local **Ollama / MLX** (`127.0.0.1` only), or instant offline rules.
   - Hybrid keyword + vector search matches meaning (`"cab bill"` → `"Uber Trip Receipt"`).
6. **Offline Meetings, Call Audio & Voice Dictation (`⌥D`)**
   - Mic dictation with filler removal and spoken punctuation, plus optional **bot-free remote call audio** (CoreAudio Process Taps on macOS 14.2+).
   - Exports decisions, tasks, and dates to **Apple Reminders** and write-only **Apple Calendar**.
7. **Forms, App Control, Screen Vision OCR, Vault & Chrome Bridge**
   - Multi-field form filler (**never clicks Submit**), window tiling, closed menu commands, opt-in compositor-safe `ScreenCaptureKit` + Vision OCR, AES-GCM `vault.enc`, Secret-Leak Guard, `⌥Space` Ask bar, and local-only Chrome extension (`chrome-extension/`).

---

## Build & Install

Requires macOS 14+ and Swift 6+ / Xcode.

```bash
git clone https://github.com/harsh-mr/nearhand.git
cd nearhand
./scripts/build-app.sh     # Builds dist/Nearhand.app (v0.4.0, icon + nearhand-cli)
./scripts/make-dmg.sh      # Packages dist/Nearhand.dmg drag-and-drop installer
open dist/Nearhand.app
```

Grant **Accessibility** when prompted (Nearhand opens straight to a 3-step Quick Setup screen with a live test box, and activates shortcuts automatically as soon as access is turned on). Microphone, Speech, System Audio, Screen Recording, Contacts, Calendar, and Reminders are all opt-in.

## Connect Claude Code / Cursor (MCP Server)

```json
{
  "mcpServers": {
    "nearhand": {
      "command": "/Applications/Nearhand.app/Contents/MacOS/nearhand-cli",
      "args": ["mcp"]
    }
  }
}
```

## CLI Commands

```bash
nearhand-cli doctor
nearhand-cli index ~/Downloads
nearhand-cli semantic "cab bill"
nearhand-cli query --title "IndiGo Web Check-In" --field "PNR"
nearhand-cli ui-tree
nearhand-cli skills
nearhand-cli organize ~/Downloads
nearhand-cli ask "remind me to send invoice tomorrow at 3pm"
nearhand-cli agent "What am I pointing at?"
nearhand-cli mcp
nearhand-cli dictate-clean "um hello comma new line thanks period"
nearhand-cli brief meeting-notes.txt
nearhand-cli control "tile left"
nearhand-cli guard "OPENAI_API_KEY=sk-proj-1234567890abcdefghijklmnop"
```

## Credits & License

MIT License. Computer Use Accessibility wake-up, batched UI-tree walking, `AXPress`-first actions, and cursor pointing patterns are adapted from [skyfall](https://github.com/harsh-mr/skyfall) (MIT License, Copyright (c) 2026 Kamil Pyć). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
