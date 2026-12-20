# PwrImmich

PowerShell client for Immich whose search results come back **already mapped to
the original files on your file share**, so a query can be piped straight into anything
that takes a path.

**Documentation:** [shoji-labs.github.io/docs/pwrimmich](https://shoji-labs.github.io/docs/pwrimmich/). `Get-Help <command> -Online` opens a command's page.

## Setup

**None.** `Find-ImmichAsset` auto-connects: with no config it uses
`$env:PWRIMMICH_URL` and reads the API key from
`op://Private/immich-api/API_KEY`.

Override either with an environment variable - set them in
`PSModules/profile.ps1` next to `$env:GitHubEmail`:

| Variable | Default |
|---|---|
| `PWRIMMICH_URL` | none - required unless `Connect-Immich` ran |
| `PWRIMMICH_PATH_MAP` | none - a JSON object of container path to UNC path |
| `PWRIMMICH_SECRET_REFERENCE` | `op://Private/immich-api/API_KEY` |

`Connect-Immich` persists a config that wins over both. Use it to point at a
different vault, item or path map:

```powershell
# A 1Password reference - the key is read per call and never written to disk
Connect-Immich -BaseUrl 'https://photos.example.com' -OnePasswordItem 'immich-api'

# Another vault or field
Connect-Immich -BaseUrl 'https://photos.example.com' `
               -OnePasswordItem 'immich-api' -OnePasswordVault 'HomeOps'

# Plaintext in config.json, for a machine without `op`
Connect-Immich -BaseUrl 'https://photos.example.com' -ApiKey $key
```

The API key comes from the Immich web UI: Account Settings -> API Keys.

Nothing is written to disk unless you run `Connect-Immich` - auto-connecting is
a convenience, not a silent edit to your profile. With a 1Password reference
the key is resolved once per cmdlet call, which may prompt for unlock.

## Searching

```powershell
# By file name
Find-ImmichAsset -Query 'IMG_1234'

# By image content, using the CLIP index
Find-ImmichAsset -Query 'sailboat at sunset' -Smart -Limit 20

# Newest assets - the cheapest way to check the path map still resolves
Find-ImmichAsset -Limit 5 -TestPath
```

Output is a table of `Taken`, `FileName`, `Size`, `On` and `Path`. The `On`
column is the mapping status:

| `On`   | Meaning |
|--------|---------|
| `yes`  | mapped to a UNC path, not checked |
| `ok`   | mapped and the file is there (`-TestPath`) |
| `MISS` | mapped but **not** on the share - drift, or a deleted original |
| `no`   | no UNC counterpart; `Path` is empty and `Path` column shows the container path |

`-TestPath` is off by default because it touches the share once per asset.

## Piping

The objects are the point - the table is just a view.

```powershell
# Open the originals
Find-ImmichAsset -Query 'DSC' -ShareOnly | ForEach-Object { Get-Item -LiteralPath $_.Path }

# Find mapping drift
Find-ImmichAsset -Query '2019' -TestPath -ShareOnly | Where-Object { -not $_.Exists }

# Total size of a match set
Find-ImmichAsset -Query 'vacation' -Smart -Limit 500 |
    Measure-Object -Property SizeBytes -Sum
```

## How the mapping works

Immich stores the path an asset has inside its container. The path map turns
that into a UNC path by prefix:

| Immich path | UNC path |
|---|---|
| `/mnt/media/photos` | `\\nas\Photos` |

It is configuration, not code: set `PWRIMMICH_PATH_MAP` to a JSON object, or
pass `Connect-Immich -PathMap`. Longest prefix wins, so nested entries resolve
to the most specific one regardless of declaration order.

**Nothing detects drift.** The map has to follow the mounts the Immich server
was deployed with. `-TestPath` is how you find out that it didn't: a run where
everything reports `MISS` means the map is stale, not that the photos are gone.

**Assets uploaded through Immich have no UNC counterpart.** They live on the
server's own library volume, not on the share. They are returned with `OnShare`
false and an empty `Path` rather than a plausible-looking guess; `-ShareOnly`
drops them.

## Related

`PwrHass` for Home Assistant, `PwrPrusa` for the printer. Both follow the same
shape: `Connect-*` persists config under `~/.pwr<name>`, and the query cmdlets
read it.
