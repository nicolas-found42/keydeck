# KeyDeck

KeyDeck is a native macOS menu bar app for managing AI provider API keys and viewing usage limits where providers expose them. Add multiple labeled keys per provider and choose which key your tools use. With automatic switching enabled, KeyDeck moves to another eligible key when the active account reaches the configured usage threshold (99% by default) or is rate-limited. It keeps using the new key until that account hits its own limit.

## Build from source

Requires macOS 15 or later and a Swift 6.2 or later toolchain. Run these commands from the repository root.

```sh
swift test
./Scripts/build-app.sh
open ./KeyDeck.app
```

## Key storage and environment sync

KeyDeck stores API keys in macOS Keychain. Environment sync writes active keys to `~/.config/keydeck/env.zsh` with owner-only permissions, adds a source line to `~/.zshenv` for new Zsh shells, and uses `launchctl setenv` to make the keys available to newly launched GUI apps. Usage checks go directly to provider APIs.
