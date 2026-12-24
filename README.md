# Nearhand

**A full-fledged, 100% local AI agent for macOS — zero cloud, zero bots, zero leaks.**

Built in native Swift for macOS 14+ (with built-in Apple Intelligence support on macOS 26+).

---

## What Nearhand Does

1. **Paste Without Copying (`⌃⇧V`) & File Attach**
   - Flight check-in page → pulls your PNR (`K9P4LM`) from Downloads, Calendar, or Chrome Bridge.
   - Address / ID / bank request → pulls from your encrypted Vault (**Touch ID** required before paste).
   - Reimbursement or document request → finds and attaches the matching PDF/receipt.
2. **On-Device AI Brain (Zero Cloud)**
   - Automatically uses **Apple `FoundationModels`** on macOS 26+, an optional local **Ollama / MLX** server on `127.0.0.1` (non-loopback hosts are blocked), or instant offline rules with zero downloads.
   - Powers Smart Paste reranking, smarter meeting briefs, and multi-step planning.
3. **Local Semantic Search**
   - Finds `"Uber Trip Receipt"` when you search `"cab bill"` and `"IndiGo Booking Reference"` when you search `"flight code"`, using local vectors stored in SQLite (Touch ID secret text is never indexed).
4. **Multi-Step Local AI Agent (`Agent` tab & CLI)**
   - Runs **Observe → Plan → Safety Gate → Act → Verify** across local tools (`search_memory`, `read_screen`, `inspect_form`, `list_closed_menus`, `create_reminder`, `run_app_action`, `scan_secrets`, `generate_meeting_brief`).
   - Pauses for approval before sensitive actions, has a one-click **Stop** button, and logs everything to `action-log.jsonl`.
5. **Zero-Leak Local MCP Server (`nearhand-cli mcp`)**
   - Connects **Claude Code**, **Cursor**, or local agents over stdio using JSON-RPC 2.0.
   - Automatically scrubs API keys, cards, PAN/SSN, JWTs, and Vault secrets before anything leaves Nearhand. Actions are dry-run by default.
6. **Offline Meetings, Call Audio & Voice Dictation (`⌥D`)**
   - Records your mic offline and optionally captures remote call audio (Zoom/Meet/Teams) with **CoreAudio Process Taps** (macOS 14.2+, no meeting bots or virtual drivers).
   - Exports decisions/tasks/dates to **Apple Reminders** and write-only **Apple Calendar**.
7. **Compositor-Safe Screen Vision OCR (Opt-In)**
   - Optional `ScreenCaptureKit` + Vision OCR fallback when an app hides text from Accessibility — excludes password managers and Nearhand itself at the WindowServer level.
8. **Multi-Field Form Filler & Approved App Control**
   - Fills reviewed form fields without ever clicking **Submit**.
   - Tiles windows, opens apps, and presses closed menu-bar commands behind a deterministic Safety Gate.
9. **Encrypted Personal Vault & Secret-Leak Guard**
   - AES-GCM encrypted `vault.enc` with Keychain key. Warns before secrets leak into chats or browsers with one-click **Paste Redacted**.
10. **Ask Your Mac (`⌥Space`) & Optional Local Chrome Bridge**
    - Instant launcher bar plus an unpacked Chrome extension (`chrome-extension/`) talking strictly to `127.0.0.1:47821`.

---

## Build & Install

Requires macOS 14+ and Swift 6+ / Xcode.

```bash
git clone https://github.com/harsh-mr/nearhand.git
cd nearhand
./scripts/build-app.sh     # Builds dist/Nearhand.app (includes icon + nearhand-cli)
./scripts/make-dmg.sh      # Packages dist/Nearhand.dmg drag-and-drop installer
open dist/Nearhand.app
```

Grant **Accessibility** when prompted. Microphone, Speech, System Audio, Screen Recording, Contacts, Calendar, and Reminders are all opt-in.

## Connect Claude Code / Cursor (MCP)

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
nearhand-cli ask "remind me to send invoice tomorrow at 3pm"
nearhand-cli agent "Find my cab receipt"
nearhand-cli mcp
nearhand-cli dictate-clean "um hello comma new line thanks period"
nearhand-cli brief meeting-notes.txt
nearhand-cli control "tile left"
nearhand-cli guard "OPENAI_API_KEY=sk-proj-1234567890abcdefghijklmnop"
```

## License

MIT
