# Nearhand

**Paste without copying** — a 100% local-first macOS assistant that understands what you need right now, pulls it from your Mac, and asks before inserting.

Everything runs offline on your Mac with zero accounts, zero cloud uploads, and Touch ID protection for sensitive data.

## What Phase 1 Does

Press **`⌃⇧V`** anywhere (customizable — avoids macOS's built-in `⌘⇧V` Paste Without Formatting):

- **Flight check-in page** → Pulls your exact 6-character PNR (`K9P4LM`) from tickets in `~/Downloads`.
- **Someone asks for your address** → Suggests your Home Address from your encrypted Vault (**Touch ID** before paste).
- **Reimbursement form** → Finds and suggests the matching Uber / hotel / SaaS invoice PDF attachment.
- **Someone asks for a document** → Finds your resume, contract, or ID scan and attaches it (or lets you drag the file chip).

Also included in Phase 1:
- **Encrypted Personal Vault (`vault.enc`)** — AES-GCM encrypted with a key stored in macOS Keychain. Touch ID items never store plaintext values inside the search index.
- **Secret-Leak Guard** — Catches API keys (OpenAI, Anthropic, AWS, GitHub, Stripe, Slack, Google), private keys, JWTs, Luhn-checked credit cards, PAN, SSN, and Vault secrets before pasting into browsers or chat apps.
- **Optional Local Loopback Brain** — Instant zero-download local rules by default, or optionally point to local MLX/Ollama (`http://127.0.0.1:11434`). Non-loopback endpoints are strictly rejected.
- **Try It Playground** — Test all 3 Smart Paste flows and the Secret-Leak Guard right inside the app with one click (**Seed Sample Data**).

## Build & Run on Apple Silicon Mac

Requirements: macOS 14+ and Swift 6+ / Xcode.

```bash
git clone https://github.com/harsh-mr/nearhand.git
cd nearhand
./scripts/build-app.sh
open dist/Nearhand.app
```

Grant **Accessibility** when prompted (System Settings → Privacy & Security → Accessibility). Everything else is opt-in.

## CLI Utilities

```bash
swift run nearhand-cli doctor
swift run nearhand-cli index ~/Downloads
swift run nearhand-cli query --title "IndiGo Web Check-In" --field "PNR"
swift run nearhand-cli guard "OPENAI_API_KEY=sk-proj-1234567890abcdefghijklmnop"
```

## Roadmap (1 Local Core → Plug-in Modules)

- **Phase 1 (Current):** Shared local core + Touch ID Vault + **Smart Paste & File Attach (`⌃⇧V`)** + **Secret-Leak Guard**
- **Phase 2:** Local Voice Dictation (`Fn`) + Ask Your Mac search bar (`⌥Space`) + optional local Mail/Chrome sources
- **Phase 3:** Offline Call & Meeting Notes → Apple Calendar & Reminders + Multi-field Form Filler
- **Phase 4:** Approved App Control (multi-step tasks with click-to-approve)

## Privacy Design

- Hard-skips `AXSecureTextField` password inputs and password managers (1Password, Bitwarden, Apple Passwords, Keychain Access, Dashlane, KeePassXC).
- Uses transient pasteboard markers (`org.nspasteboard.TransientType`) and restores your previous clipboard after pasting.
- Floating cursor popup is non-focusing and excluded from screen sharing (`sharingType = .none`).
- No telemetry, no analytics, no remote servers.

## License

MIT
