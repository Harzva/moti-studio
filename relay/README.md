# MobileCode Token Relay

Minimal backend relay for bundled MobileCode model presets. The Android app can call this relay without embedding provider API keys in the APK, while custom provider settings remain direct and user-owned.

## Endpoint

- `POST /v1/provider`
- `POST /v1/capabilities`
- `POST /v1/tools/web_search`
- `POST /v1/tools/fetch_url`

Request envelope:

```json
{
  "provider": "mimo",
  "flavor": "anthropic",
  "body": {
    "model": "mimo-v2.5-pro",
    "messages": []
  }
}
```

`deepSeek`, `deepSeekAuto`, and `deepseek-official` resolve to the same
DeepSeek host credential. For `deepseek-v4-flash-vision-exp`, the relay accepts
one non-streaming request containing one inline PNG/JPEG/WebP/GIF image and
text. The declared MIME must match the image file signature. Tool/function
fields, forged media types, and unsupported message parts are rejected before
upstream I/O. The relay remains a provider transport only: it does not expose a
DSH session, shell, Phone Use, or execution tools.

Vision is fail-closed. The host must set `DEEPSEEK_VISION_ENABLED=true` only
after that deployment has verified model access. `POST /v1/capabilities`
returns a credential-free, `no-store` capability document; MobileCode checks it
before the file picker and again before uploading approved media. The provider
endpoint independently rejects vision while the flag is off, so a modified
client cannot bypass the host policy.

## Flash Vision admission probe

Run the repository probe before enabling vision on a relay deployment:

```sh
node scripts/probe_deepseek_flash_vision.mjs --dry-run
node scripts/probe_deepseek_flash_vision.mjs
```

The second command expects `DEEPSEEK_API_KEY` to already be present in the
process environment through the host's secret manager. Do not put a key on the
command line or in a tracked file. The probe sends only a built-in synthetic
one-pixel PNG, disables tools and streaming, and emits a bounded audit report;
it rejects responses over 1 MiB and omits the request, response, credential,
and local paths.

Set `DEEPSEEK_VISION_ENABLED=true` only when the real probe exits `0` with
`"status":"passed"`. Provider rejection, invalid structured output, timeout,
or transport failure leaves vision disabled. Test the probe contract with:

```sh
node --test scripts/test_probe_deepseek_flash_vision.mjs
```

## Worker Secrets

- `MIMO_API_KEY`
- `DEEPSEEK_API_KEY`
- `TAVILY_API_KEY` optional, preferred web search backend
- `BING_SEARCH_API_KEY` optional, fallback web search backend
- `MOBILECODE_RELAY_TOKEN` optional bearer token for app-to-relay auth

## Worker Variables

- `MIMO_BASE_URL`, default `https://token-plan-cn.xiaomimimo.com/anthropic`
- `DEEPSEEK_BASE_URL`, default `https://api.deepseek.com`
- `DEEPSEEK_VISION_ENABLED`, default false; enable only after provider smoke
- `BING_SEARCH_ENDPOINT`, default `https://api.bing.microsoft.com/v7.0/search`

If no Tavily or Bing key is configured, `web_search` falls back to DuckDuckGo's public instant-answer API. That fallback is useful for smoke tests but may return fewer normal web results.

## Android Build Defines

- `MOBILECODE_MANAGED_RELAY_URL`
- `MOBILECODE_MANAGED_RELAY_TOKEN` optional

Do not commit provider keys or relay tokens.
