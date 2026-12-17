---
name: pwrimmich-search
description: "Read when searching an Immich photo library from PowerShell, finding the original file behind an Immich asset, or checking that Immich's paths still map to the file share; or when the user mentions PwrImmich, Find-ImmichAsset or Connect-Immich. Covers configuration from environment variables or Connect-Immich, the 1Password-reference and plaintext key options, content (CLIP) versus file-name search, date and type filters, -First/-Skip paging, the output object with File (the original on the share) and the Immich metadata, and how -IncludeMissing exposes path-map drift. Not for uploading to or administering Immich."
---

# PwrImmich - Immich search that returns the original files

`Find-ImmichAsset` searches an Immich server and returns each match mapped
to its original file on the file share, so results pipe straight into
anything that takes a path.

## Configuration

Either environment variables:

| Variable | Meaning |
|---|---|
| `PWRIMMICH_URL` | the server's base URL (required) |
| `PWRIMMICH_PATH_MAP` | JSON object: container path prefix to share path prefix |
| `PWRIMMICH_SECRET_REFERENCE` | an `op://` reference for the API key |

or a saved config, which wins over them:

```powershell
Connect-Immich -BaseUrl 'https://photos.example.com' -OnePasswordItem 'immich-api' -PathMap @{ '/mnt/media/photos' = '\\nas\Photos' }
Connect-Immich -BaseUrl 'https://photos.example.com' -ApiKey $key   # plaintext, for a machine without op
```

The config is `~/.pwrimmich/config.json`. With a 1Password reference only
the reference is saved; the key is resolved through PwrOnePass, which may ask
for an unlock once. The API key comes from the Immich web UI (Account
Settings > API Keys). Never echo a key, and never put a real server name,
share path or vault item into code or docs: use placeholders as above.

## Searching

```powershell
Find-ImmichAsset 'sailboat at sunset' -First 20          # image content (CLIP)
Find-ImmichAsset 'IMG_1234' -ByFileName                  # file-name substring
Find-ImmichAsset -TakenAfter 2024-06-01 -TakenBefore 2024-06-30 -Type VIDEO
Find-ImmichAsset 'beach' -Detailed                       # adds recognised people and fuller EXIF
```

- Paging is `-First` and `-Skip`. No `-First` means every match, which can be
  a lot of API pages: give one unless all are wanted.
- `-IncludeTotalCount` is accepted but ignored with a warning: Immich does not
  report a total.

## The output

One `PwrImmich.Asset` per match: `File` (a `FileInfo` for the original on the
share), `FileName`, `TakenAt`, `Type`, `People`, `Camera`, `Lens`, `Place`,
`City` and the rest of Immich's record (size, dimensions, checksum, ids,
`OriginalPath`).

```powershell
Find-ImmichAsset 'boat' -First 50 | ForEach-Object File | Copy-Item -Destination .\picks
Find-ImmichAsset 'vacation' -First 500 | Measure-Object -Property SizeBytes -Sum
```

`File` is what is on disk now and the Immich fields are what the server
recorded; comparing them shows a changed original.

## Path-map drift

Immich stores each asset's path inside its container; the path map turns
that into a share path by the longest matching prefix. Nothing detects when
the map goes stale. Assets with no file on the share are dropped unless
`-IncludeMissing` is given, which keeps them with `File` empty: a run where
everything comes back missing means the map no longer matches the server's
mounts, not that the photos are gone. Assets uploaded through Immich itself
live on the server's library volume and never have a share file.
