# Quota reads without generating work

Reviewed December 24, 2026 against the linked primary sources and read-only API responses. The [fetcher](../../Sources/KeyDeckCore/UsageFetcher.swift) separates provider quotas from observed wallet highs and plan examples. These readings do not trigger account switching.

## Groq

**Skip inference on refresh.** The original KeyDeck refresh sent a `POST /openai/v1/chat/completions` with “Ping” and a one-token output cap. That still counts as a [completion request](https://console.groq.com/docs/api-reference). At one successful refresh every ten minutes that would be 144 requests/day per polled key. Groq [lists 100 requests/day](https://console.groq.com/docs/rate-limits) for `openai/gpt-oss-20b` on Free. This explains a plausible drain without establishing actual account usage.

- Bearer-authenticated `GET https://api.groq.com/openai/v1/models` and `/models/{model}` return [model metadata](https://github.com/groq/groq-python/blob/main/src/groq/types/model.py). Neither the [public API](https://github.com/groq/groq-python/blob/main/api.md) nor the rate-limit docs establish a way to read each model’s current organization counters from these calls. Link to [Organization Limits](https://console.groq.com/settings/limits). [Project limits](https://console.groq.com/docs/projects) can be lower, and keys can share a ceiling.
- On an existing model response, [Groq’s headers](https://console.groq.com/docs/rate-limits#rate-limit-headers) use `x-ratelimit-{limit,remaining,reset}-requests` for requests/day and `…-tokens` for tokens/minute. Resets are durations. Other windows, including requests/minute and tokens/day, remain unknown. KeyDeck has no proxy to observe harness traffic. [Prometheus](https://console.groq.com/docs/prometheus-metrics) is Enterprise-only and reports model/project rates over five minutes.

## TinyFish

- With `X-API-Key`, [GET https://agent.tinyfish.ai/v1/wallet](https://docs.tinyfish.ai/account-billing/wallet/api) gives decimal string `available_balance` and `currency`. Preserve negatives. Legacy accounts can return `404 FEATURE_NOT_AVAILABLE`. There is no fixed wallet capacity. The [wallet response](https://docs.tinyfish.ai/api-reference/wallet/get-wallet) includes contract rates. KeyDeck divides the balance by the applicable step or minute rate and rounds down.
- [Hobby allowances](https://docs.tinyfish.ai/account-billing/limits) are shared across keys and independent of wallet funds. Builder charges from the first call. [Pricing](https://www.tinyfish.ai/pricing) describes 500 searches per hour and 1,000 fetched URLs per day but also says both reset at midnight UTC. Avoid hard-coded bars.
- [Usage totals](https://docs.tinyfish.ai/api-reference/usage/get-usage-totals) report daily units for search and fetch. A read with today as the inclusive UTC start and tomorrow as the exclusive end returned HTTP 200 and `total_units`. The response does not identify the caller’s remaining free allowance. KeyDeck avoids reading individual queries and URLs.

## Keenable

Both beta reads are free with `X-API-Key` and cover the entire organization.

- [GET https://api.keenable.ai/v1/billing](https://docs.keenable.ai/api-reference/billing) returns `account.as_of` and `account.balance.available.{amount_decimal,amount,currency}`. Prefer the decimal string. The estimate combines free allowance, prepaid funds and grants. It has no fixed maximum.
- [GET https://api.keenable.ai/v1/usage](https://docs.keenable.ai/api-reference/usage) accepts inclusive UTC dates `from` and `to`. KeyDeck sums credits across all keys and Console usage for the UTC calendar month. [Billing periods](https://docs.keenable.ai/credits) can start on the organization’s activation day. The usage API does not separate free and prepaid spending, so subtracting calendar-month usage from 100,000 cannot establish remaining free credits. KeyDeck uses the reported spendable balance for purchasing estimates. The standard $400 allowance is a reference for the bar, which expands for larger balances.

## Hugging Face

Use a bearer user token with `https://huggingface.co` for the following [Hub API routes and schemas](https://huggingface.co/.well-known/openapi.json). Keep personal and organization readings separate.

| Resource | Read and interpretation |
| --- | --- |
| ZeroGPU | [GET /api/spaces/zero-gpu/quota](https://github.com/huggingface/huggingface_hub/blob/main/src/huggingface_hub/hf_api.py#L8616-L8654) gives **remaining** GPU-seconds `current` out of `base`, nullable ISO `resetsAt` and paid seconds `overquotaUsed`. Optional `runs.{remaining,limit,used,resetsAt}` supports a second bar with an independent reset. |
| Shared credits | [GET /api/settings/billing/credits](https://huggingface.co/docs/huggingface_hub/package_reference/hf_api#huggingface_hub.HfApi.get_credits) or `/api/organizations/{name}/billing/credits` returns `balanceUsd`, `billingMode` and `balances[].{type,balanceUsd,expiresAt?}` for included, granted and purchased funds. Fine-grained tokens need billing read permission. [Several services spend these credits](https://huggingface.co/docs/hub/billing). No original total is supplied. Postpaid accounts may continue at zero. |
| Inference Providers | `GET /api/settings/billing/usage-by-inference-session` returns `periods[].sessions[].{id,requestCount,costCents}`. [GET /api/organizations/{name}/billing/usage/inference](https://huggingface.co/docs/inference-providers/pricing) requires organization billing read permission and returns daily `[{period,usage:[{model,provider,requestCount,costCents,…}]}]`. Follow pagination and allow two hours of lag. Neither gives remaining spend. The documented `/api/settings/inference-providers/usage-limits` operation is PUT only. |
| Hub requests | Read [rate headers](https://huggingface.co/docs/hub/rate-limits) from necessary responses. Match `RateLimit` fields `r` (remaining) and `t` (reset seconds) with `RateLimit-Policy` fields `q` (limit) and `w` (window seconds) by bucket. API, resolvers and pages have separate five-minute windows. A HEAD on a public model config and a HEAD on the models page returned separate headers with no file body. The page limit applies to this HTTP client and may differ from a signed-in browser. These reads count toward their own windows. |
| Storage | [Public and private storage](https://huggingface.co/docs/hub/storage-limits) depend on plan, grants, add-ons and seats. History counts too. No documented account-wide used/limit pair found. `GET /api/settings/billing/usage-v2` requires integer `startDate` and `endDate` but lacks a response schema. Use [Billing](https://huggingface.co/settings/billing) for missing gauges. |
| Jobs and dedicated endpoints | `GET /api/settings/billing/usage/jobs` exposes `usage.usedMicroUsd` and `usage.totalMinutes` for the period. Separately, the [Endpoints SDK](https://github.com/huggingface/huggingface_hub/blob/main/src/huggingface_hub/hf_api.py#L10400-L10438) reads `GET https://api.endpoints.huggingface.cloud/v2/compute/{namespace}` for [hardware-specific](https://github.com/huggingface/huggingface_hub/blob/main/src/huggingface_hub/_inference_endpoints.py) `computes[].quota.{usedAccelerators,maxAccelerators}`. This measures deployment capacity. |

## What changed in KeyDeck

The native menu cards below use synthetic responses. The baseline at 240960d issued a completion for a Groq reading. The revised [model catalog](https://console.groq.com/docs/api-reference#models) returned context and completion limits in a live metadata read, with no rate headers. The app can display a dated response sample without making another inference request.

### Earlier menu cards

![Two cash amounts, a sync message and a Groq sample with one request left](../screenshots/provider-usage-before.png)

### Current menu cards

![Wallet balances, separate calendar-month usage, Hub quotas and Groq model details](../screenshots/provider-usage.png)

The [quota tests](../../Tests/KeyDeckCoreTests/ProviderUsageTests.swift) cover read-only Groq refresh, response dates, permission failures, distinct quota windows, unit prices and shared allowances.
