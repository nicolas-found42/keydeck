# KeyDeck

<img src="Resources/Brand/KeyDeck.png" width="96" height="96" alt="KeyDeck Pocket Key Fan app icon">

KeyDeck is a native macOS menu bar app for managing API keys for coding agents and other tools. Keep several labeled keys per provider, see which key is active, and check remaining usage where the provider reports it. Your tools connect directly to their providers.

[Quick start](#quick-start) · [Learn](#learn) · [Guides](#guides) · [Reference](#reference)

## Quick start

### Build from source

Requires macOS 15 or later and Swift 6.2 or later. Run these commands from your KeyDeck checkout.

```sh
./Scripts/build-app.sh
open ./KeyDeck.app
```

1. In the KeyDeck window, pick a provider. Choose **Add Provider** if it is missing.
2. Click **Add Key**, enter a label, paste the provider key, and save. To bring in an existing key, choose **Import ~/.zshenv** and select the entries you want.
3. Click **Sync Env**. Open a new terminal window or relaunch your coding tool so it can read the provider’s [environment variable](#provider-usage-and-default-variables).

Use the key icon in the macOS menu bar to check usage or reopen the manager with **Manage Keys…**. To keep the app in Applications, drag the built `KeyDeck.app` there from the checkout.

![KeyDeck manager showing OpenCode Go usage for a primary and reserve account, with the primary key active and automatic switching enabled](docs/screenshots/keydeck-manager.png)

*The manager with sample accounts and usage.*

## Learn

### Providers and active keys

A provider groups related credentials, their usage, and the variable names your tools read. Give each account a label you can recognize, such as **Primary** or **Reserve**. **Set Active** selects the key KeyDeck exports for that provider. Additional keys stay available when you want to switch or [enable automatic switching](#usage-and-automatic-switching).

### Key storage and environment sync

KeyDeck stores credentials in one macOS Keychain item. When you sync, it writes the active keys and their aliases to `~/.config/keydeck/env.zsh` with `0600` permissions. KeyDeck adds a source block to `~/.zshenv` for new Zsh shells and calls `launchctl setenv` for newly launched GUI apps.

With **Auto-sync on key change or auto-swap** enabled, KeyDeck syncs when the active key changes and reapplies the exports at launch. If a tool still picks up an old key, see [Fix a tool that uses the wrong key](#fix-a-tool-that-uses-the-wrong-key).

### Usage and automatic switching

KeyDeck checks usage when it starts and every 10 minutes by default. Click **Refresh Usage** to fetch a new snapshot. The [provider reference](#provider-usage-and-default-variables) lists the meters each integration can show.

On providers that offer automatic switching, KeyDeck can move to another enabled account when the active account reaches the threshold or the provider reports a rate limit. OpenCode Go enables this by default at 99%. After a switch, KeyDeck stays on the new account through earlier accounts’ resets. Keeping requests on one account helps keep its prompt cache warm.

### Meta API keys and Muse Code allowance

A Meta Model API key can occupy the active slot for your tools. A Muse Code device credential creates a separate usage-only account. KeyDeck keeps that credential in Keychain and uses it to request the subscription’s five-hour and weekly allowances. When Meta omits a window, KeyDeck leaves it unavailable. See [Use a Meta key in OMP](#use-a-meta-key-in-omp) for the API-key setup.

![Meta Coding Plan in KeyDeck showing an active Model API key and a separate Muse Code subscription with five-hour and weekly usage bars](docs/screenshots/meta-coding-plan.png)

*A Meta API key and Muse Code allowance side by side, using sample data.*

## Guides

### Use a Meta key in OMP

1. In KeyDeck, select **Meta Coding Plan** and make the intended API key [active](#providers-and-active-keys).
2. Open the provider settings with the sliders button. Make sure the [Meta alias](#provider-usage-and-default-variables) `META_API_KEY` is among the secondary variables, then save and click **Sync Env**.
3. Run the following in a fresh terminal. The first line checks that the variable is set while keeping its value out of the terminal output. The second sends a one-prompt test to the Meta Model API.

```sh
test -n "$META_API_KEY" && \
  omp -p --model meta/muse-spark-1.3 --no-session --no-tools --no-context-files 'Reply with OK.'
```

For available Meta models, run `omp models meta`. See [OMP’s credential documentation](https://omp.sh/docs/secrets) for sign-ins and stored keys.

### Fix a tool that uses the wrong key

Check the [active account](#providers-and-active-keys) and the provider’s [exported variable names](#provider-usage-and-default-variables). Click **Sync Env**, then start a fresh shell or relaunch the app you use to start the tool. If the wrong key persists, check the tool’s credential settings for a saved key or a setting that supplies another value. KeyDeck’s manager can flag some overrides in OpenCode and Hermes configuration.

### Run the test suite

```sh
swift test
```

If `swift test` reports that it cannot find `TestingMacros` and your Command Line Tools installation ships the plugin under `host/plugins/testing`, load that library explicitly.

```sh
swift test -Xswiftc -load-plugin-library \
  -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
```

## Reference

### Provider usage and default variables

These are the default [export names](#key-storage-and-environment-sync) when adding a built-in provider. Edit the provider settings to change its primary name or add an alias. The available [usage meters](#usage-and-automatic-switching) depend on what the key and account can access.

| Provider | Default variable and aliases | Usage shown |
| --- | --- | --- |
| OpenCode Go | `OPENCODE_API_KEY`, `OPENCODE_GO_API_KEY` | Five-hour, weekly, and monthly limits |
| OpenRouter | `OPENROUTER_API_KEY` | Key limit for a capped key, or credit balance for an uncapped key when accessible |
| Z.ai (GLM) | `ZAI_API_KEY` | Token windows and tool usage limits |
| Mistral Vibe | `MISTRAL_API_KEY` | Vibe and API budgets when the key can read billing data |
| MiniMax | `MINIMAX_API_KEY`, `MINIMAX_CODING_API_KEY` | Five-hour and weekly limits |
| Firecrawl | `FIRECRAWL_API_KEY` | Credits and tokens |
| Ollama Cloud | `OLLAMA_CLOUD_API_KEY` | Session and weekly limits, plus account or request totals when available |
| Groq | `GROQ_API_KEY` | Requests per day and tokens per minute for `openai/gpt-oss-20b` |
| Meta Coding Plan | `META_MUSE_API_KEY`, `META_API_KEY` | Five-hour and weekly allowance for a [Muse Code device session](#meta-api-keys-and-muse-code-allowance) |
| TinyFish | `TINYFISH_API_KEY` | Wallet balance on supported accounts |
| Keenable | `KEENABLE_API_KEY` | Available account balance |
| Custom Provider | Set the variable in provider settings | Key storage and environment sync |

Groq samples usage with one small completion per key checked. Scheduled refresh samples the active enabled Groq key. **Refresh Usage** can also sample other enabled Groq keys. [Groq rate-limit headers](https://console.groq.com/docs/rate-limits)

### Launch options

Pass these flags to `KeyDeck.app/Contents/MacOS/KeyDeck` when starting the app from a shell.

| Option | Effect |
| --- | --- |
| `--import-service-keys` | Imports `TINYFISH_API_KEY` and `KEENABLE_API_KEY` from the KeyDeck process environment. See [providers and active keys](#providers-and-active-keys). |
| `--import-muse-allowance-from-stdin` | Reads one Muse Code device token from standard input and adds it to an existing Meta provider as a [usage-only account](#meta-api-keys-and-muse-code-allowance). |
