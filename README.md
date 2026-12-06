# dsh-desktop-releases

Release feed for **DSH Desktop**. Public on purpose: the shell fetches this feed and
the installers without authentication.

## Layout

- `updates/stable.json` — manifest for the `stable` channel (default).
- `updates/beta.json` — manifest for the `beta` channel.
- Installers live in **Releases** under tag `v<version>`, asset
  `dsh-desktop-<version>-amd64-installer.exe`.

Base URL baked into the shell at build time:
`https://raw.githubusercontent.com/<owner>/dsh-desktop-releases/main/updates`.
The shell requests `<base>/<channel>.json`.

## Manifest

```json
{
  "version": "0.2.0",
  "channel": "stable",
  "minVersion": "0.2.0",
  "url": "https://github.com/<owner>/dsh-desktop-releases/releases/download/v0.2.0/dsh-desktop-0.2.0-amd64-installer.exe",
  "sha256": "<hex>",
  "notes": "what changed"
}
```

- `channel`: a `stable` client ignores a `beta` manifest; a `beta` client accepts both.
- `minVersion` newer than the running build makes the update mandatory (no "later").
- `sha256` is required; the shell refuses an installer that does not match it.
- There is no downgrade: manifests only move versions forward.

## Publication order

1. Build the installer with `-ldflags "-X main.shellVersion=<version> -X main.defaultUpdateFeedBase=<base>"`.
2. Compute `sha256`.
3. Upload the asset under tag `v<version>`.
4. Download it from the public URL and verify the hash.
5. Write the channel manifest **last** (this commit). Promote to `stable.json`
   only after the clean-machine acceptance.

The placeholders in `updates/` carry an empty `url` until the first release; the
shell treats that as "no update available".
