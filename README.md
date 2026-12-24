# Nearhand

**One 100% local Mac assistant that handles everything — starting with Paste Without Copying.**

Zero cloud uploads, zero accounts, zero bots. Built in native Swift for macOS 14+ on Apple Silicon.

---

## Everything Included (Phases 1–4)

### 1. Paste Without Copying (`⌃⇧V`) & File Attach
- **Flight check-in page** → Pulls your exact 6-character PNR (`K9P4LM`) from tickets in `~/Downloads`, Apple Calendar, or Chrome Bridge.
- **Someone asks for your address** → Suggests your Home Address from your encrypted Vault (**Touch ID** before paste).
- **Reimbursement form** → Finds and attaches the matching Uber / hotel / SaaS invoice PDF.
- **Someone asks for a document** → Finds your resume, contract, or ID scan and pastes/attaches it (or drag the file chip directly).

### 2. Encrypted Personal Vault & Secret-Leak Guard
- **Vault (`vault.enc`)** — AES-GCM encrypted with a key stored in macOS Keychain. Touch ID items never store plaintext values in the search index.
- **Secret-Leak Guard** — Catches API keys, private keys, JWTs, Luhn-checked credit cards, PAN, SSN, and Vault secrets before pasting into chats or browsers, offering one-click **Paste Redacted**.

### 3. Local Voice Dictation (`⌥D`) & Ask Your Mac (`⌥Space`)
- **Offline Voice Dictation** — Uses on-device Apple Speech Recognition (`requiresOnDeviceRecognition = true`) with automatic filler removal (*"um"*, *"uh"*, *"you know"*) and spoken punctuation.
- **Ask Your Mac (`⌥Space`)** — One floating bar to search everything locally (Vault, Downloads, Meetings, Calendar, Contacts, Clipboard) or trigger actions (*"remind me to send invoice tomorrow at 3pm"*, *"fill form"*, *"tile left"*).
- **Local-Only Chrome Bridge** (`chrome-extension/`) — Optional unpacked Chrome extension talking strictly to `127.0.0.1:47821` with a local token to extract PNRs/receipts from Gmail/web tabs without any cloud server.

### 4. Offline Call & Meeting Notes + Multi-Field Form Filler
- **Offline Meetings** — Records locally on-device (no bots), generates structured briefs (Summary, Decisions, Open Questions, Action Items with owners/due dates, Scheduled Follow-Ups), indexes them for Smart Paste & Ask, and exports to **Apple Reminders** & write-only **Apple Calendar** via `EventKit`.
- **Multi-Field Form Filler** — Inspects visible non-password form fields via Accessibility, previews matches from Vault & Downloads, asks Touch ID if needed, and fills fields — **never clicks Submit**.

### 5. Approved App Control
- **Fast local commands** — Window tiling (`tile left`, `tile right`, `maximize`, `center`), app launching, scrolling, and **closed `AXMenuBar` commands** (*"export as PDF"* without opening menus).
- **Deterministic Safety Gate** — Strictly outside any LLM: hard-blocks password managers, secure fields, and destructive commands; requires explicit approval for sensitive actions; logs every action locally to `action-log.jsonl`.

---

## Build & Run on Your Mac

Requirements: macOS 14+ and Swift 6+ / Xcode.

```bash
git clone https://github.com/harsh-mr/nearhand.git
cd nearhand
./scripts/build-app.sh
open dist/Nearhand.app
```

Grant **Accessibility** when prompted. Every other permission (Microphone, Speech, Contacts, Calendar, Reminders, Local Chrome Bridge) is strictly opt-in.

## CLI Commands

```bash
swift run nearhand-cli doctor
swift run nearhand-cli index ~/Downloads
swift run nearhand-cli query --title "IndiGo Web Check-In" --field "PNR"
swift run nearhand-cli ask "remind me to send invoice tomorrow at 3pm"
swift run nearhand-cli dictate-clean "um hello comma new line thanks period"
swift run nearhand-cli brief meeting-notes.txt
swift run nearhand-cli control "tile left"
swift run nearhand-cli guard "OPENAI_API_KEY=sk-proj-1234567890abcdefghijklmnop"
```

## License

MIT
