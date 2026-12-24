# Third-Party Notices

Nearhand adapts select macOS Computer Use patterns and design ideas from the following MIT-licensed open-source project:

## Skyfall

- **Repository:** https://github.com/harsh-mr/skyfall
- **License:** MIT License
- **Copyright:** Copyright (c) 2026 Kamil Pyć
- **Adapted patterns:**
  - `WebAccessibility` Chromium (`AXEnhancedUserInterface`) and Electron (`AXManualAccessibility`) wake-up with clean exit restoration.
  - Batched `AXUIElementCopyMultipleAttributeValues` UI-tree walking and multi-display Quartz coordinate mapping.
  - `AXPress`-first element interaction with `CGEvent` fallback and post-action verification.
  - `Pointing` cursor hit-testing (`"click this"`, `"what am I pointing at?"`).
  - `ActingPolicy` per-app permission model with deterministic risk confirmations.

```
MIT License

Copyright (c) 2026 Kamil Pyć

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
