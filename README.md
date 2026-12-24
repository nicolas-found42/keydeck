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
2. Click **Add Key**, enter a label, paste the provider key, and save. To bring in an existing key, choose **Import Keys** and select the entries you want.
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

Check the [active account](#providers-and-active-keys) and the provider’s [exported variable names](#provider-usage-and-default-variables). Add any alternate names your tool uses as secondary variables. Click **Sync Env**, then start a fresh shell or relaunch the app that starts the tool. Existing processes keep their old environment.

Each sync checks all active exports, including custom names, aliases and numbered keys. Auto-sync reapplies them at launch, on key changes and on the background refresh interval. This repairs changes to the generated file and the macOS login environment even when no app configuration changed.

- **Shells** — Zsh reads the managed block in `~/.zshenv`. Direct overrides in Zsh startup files cause KeyDeck to source the exports again. Bash and login `sh` read a POSIX block in `~/.profile`, `~/.bashrc` and any existing `~/.bash_profile` or `~/.bash_login`. An existing `~/.config/fish/` receives a Fish startup block.
- **Apps** — KeyDeck checks conventional `.env`, `.env.local`, `mcp.json`, `settings.json` and `config.json` locations in home dot-directories, `~/.config/<app>/` and `~/Library/Application Support/<app>/`. It includes Hermes profiles and common `agent` and `User` subfolders. Matching dotenv assignments and generic JSON environment overrides are removed so the parent environment can supply the key. Supported MCP configurations use environment references. OpenCode also supports a built-in provider ID or a single matching declared variable.
- **Additional paths** — To include a project or nonstandard location, put one home-relative path per line in `~/.config/keydeck/sources`, for example `Projects/demo/.env.local` or `Tools/example/settings.json`. Sync can edit these files. Only add files you want managed, and keep secrets out of source control. KeyDeck does not recursively search projects.
- **Scripts and isolated tasks** — Run `~/.config/keydeck/run command arg1 arg2` to load the current exports immediately before a command, even from a parent with stale keys. This launcher replaces itself with the command. Traffic goes directly to the provider.

A running app keeps its existing environment. Relaunch it after switching keys. Explicit flags, dynamic scripts, private sign-ins, sandboxes and tools that discard inherited variables can still select other credentials. KeyDeck cannot force an app to use an environment variable it ignores.

Before changing an existing configuration file, KeyDeck saves an owner-only copy in `~/.config/keydeck/backups/`. These files contain secrets. To undo a change, turn off auto-sync and restore the relevant copy. Review later edits first. If macOS prevents inspection of an optional app setting, expand **Skipped app configuration files** to see its path. This does not establish a key conflict. The manager separately flags failed sync operations or configurations it could not parse safely.

![Universal Env Sync with one skipped app file](docs/screenshots/sync.png)

<details>
<summary>Earlier sync panel with the same unreadable sample file</summary>

![Original sync panel without inspection status](docs/screenshots/sync-before.png)

</details>

### Find keys for other providers

**Import Keys** lists literal keys, tokens, passwords and secrets from shell, dotenv and JSON environment settings, including numbered names. It also offers distinct credentials from configuration backups for managed names. Choose which entries to share with shells and GUI apps. You can add any other variable name with **Add Provider**.

![Import Keys showing an existing Zsh key and two additional Hermes credentials with their sources](docs/screenshots/import-keys.png)

<details>
<summary>Earlier import behavior with the same sample files</summary>

![The earlier import sheet found only the Zsh key](docs/screenshots/import-keys-before.png)

</details>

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
| Z.ai (GLM) | `ZAI_API_KEY`, `GLM_API_KEY` | Token windows and tool usage limits |
| Mistral Vibe | `MISTRAL_API_KEY` | Vibe and API budgets when the key can read billing data |
| MiniMax | `MINIMAX_API_KEY`, `MINIMAX_CODING_API_KEY` | Five-hour and weekly limits |
| Firecrawl | `FIRECRAWL_API_KEY` | Credits and tokens |
| Ollama Cloud | `OLLAMA_CLOUD_API_KEY`, `OLLAMA_API_KEY` | Session and weekly limits, plus account or request totals when available |
| Groq | `GROQ_API_KEY` | Model context and output limits, Free plan reference, and pasted response quotas |
| Meta Coding Plan | `META_MUSE_API_KEY`, `META_API_KEY` | Five-hour and weekly allowance for a [Muse Code device session](#meta-api-keys-and-muse-code-allowance) |
| TinyFish | `TINYFISH_API_KEY` | Wallet, estimated steps or browser minutes, UTC search and fetch totals |
| Keenable | `KEENABLE_API_KEY` | Available funds, estimated calls and calendar-month usage |
| Hugging Face (custom) | `HF_TOKEN` | Hub windows, ZeroGPU, credits, Jobs, inference sessions and endpoint capacity as permitted |
| Custom Provider | Set the variable in provider settings | Key storage and environment sync |

### Reading the quota bars

**Groq** refresh reads the model catalog without sending a prompt. Choose a model to see its context and output token limits. The Free plan line is a published reference. Check [Organization limits](https://console.groq.com/settings/limits) for your specific caps. For measured requests per day and tokens per minute, copy the HTTP response headers from a call you already made to that model and click **Paste quota headers**. The sample stays in memory until you change models, replace the key or quit. Refresh cannot update it. Reset times require a response date.

![Groq model picker, token limits, organization links and Paste quota headers button](docs/screenshots/groq-limits.png)

**TinyFish** scales the balance bar to the highest amount seen for that key on this Mac, starting with its first positive reading. Step and browser-minute estimates each assume the entire wallet goes to that operation at its current price. Separate Hobby search and fetch limits can still apply.

**Keenable** reports a combined spendable balance including unused free credits, prepaid funds and grants. The bar compares it with the standard $400 allowance, expanding to the highest observed balance if it exceeds $400. Estimated calls use the organization’s unit prices. The UTC calendar-month usage total is separate because [billing periods](https://docs.keenable.ai/credits) can begin on the organization’s activation day.

**Hugging Face** uses the existing custom provider with `HF_TOKEN`. The five-minute windows show the limits returned to KeyDeck’s API, file resolution and web page requests. Refresh itself uses Hub requests. Dimmed bars marked **Past reset** are historical. Billing read permission unlocks additional personal usage, including ZeroGPU and shared credits. Endpoint access is separate. See [Billing](https://huggingface.co/settings/billing) for storage and account-specific limits.

[Provider API research and example readings](docs/research/provider-quotas.md)

### Launch options

Pass these flags to `KeyDeck.app/Contents/MacOS/KeyDeck` when starting the app from a shell.

| Option | Effect |
| --- | --- |
| `--import-service-keys` | Imports `TINYFISH_API_KEY` and `KEENABLE_API_KEY` from the KeyDeck process environment. See [providers and active keys](#providers-and-active-keys). |
| `--import-muse-allowance-from-stdin` | Reads one Muse Code device token from standard input and adds it to an existing Meta provider as a [usage-only account](#meta-api-keys-and-muse-code-allowance). |
