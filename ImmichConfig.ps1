function Get-ImmichDefaultPathMap {
    <#
    .SYNOPSIS
    The container-path -> UNC-path map from $env:PWRIMMICH_PATH_MAP (a JSON object), or an empty map.
    #>
    [CmdletBinding()]
    param()

    $map = [ordered]@{}
    if ($env:PWRIMMICH_PATH_MAP) {
        $parsed = $env:PWRIMMICH_PATH_MAP | ConvertFrom-Json -AsHashtable
        foreach ($key in $parsed.Keys) { $map[$key] = $parsed[$key] }
    }
    Write-Verbose "Default path map has $($map.Count) entries."
    $map
}

# Internal helpers. Dot-sourced by the module but deliberately NOT exported:
# they are the config contract between Connect-Immich and the query cmdlets,
# not a public surface.
#
# Credential handling lives in PwrOnePass, not here. This module used to carry
# its own op invocation, DPAPI cache and cache-clearing cmdlet; none of that
# was Immich-specific, so it moved out and any other module needing a secret
# gets the same behaviour and the same failure messages.

function Get-ImmichDefaultConfig {
    <#
    .SYNOPSIS
    The config this environment implies, with no Connect-Immich run.

    .DESCRIPTION
    So that Find-* works on a fresh machine without a setup step. Each value
    can be overridden by an environment variable - set them in
    PSModules/profile.ps1 alongside $env:GitHubEmail - and all of them by running
    Connect-Immich, which persists a config that wins over these.

    The default credential is a 1Password REFERENCE rather than a key, so the
    out-of-the-box path stores no secret anywhere. Its vault comes from
    $env:MyOnePassVault, the same variable PwrOnePass defaults to.
    #>
    [CmdletBinding()]
    param()

    if (-not $env:PWRIMMICH_URL) {
        throw "PwrImmich has no server: run Connect-Immich -BaseUrl <url>, or set PWRIMMICH_URL."
    }
    $url = $env:PWRIMMICH_URL

    if ($env:PWRIMMICH_SECRET_REFERENCE) {
        $ref = $env:PWRIMMICH_SECRET_REFERENCE
    }
    else {
        $vault = if ($env:MyOnePassVault) { $env:MyOnePassVault } else { 'Private' }
        $ref = "op://${vault}/immich-api/API_KEY"
    }

    Write-Verbose "No persisted config; defaulting to '${url}' with credential '${ref}'."

    $map = [pscustomobject]@{}
    $defaults = Get-ImmichDefaultPathMap
    foreach ($key in $defaults.Keys) {
        $map | Add-Member -NotePropertyName $key -NotePropertyValue $defaults[$key]
    }

    [pscustomobject]@{
        BaseUrl              = $url.TrimEnd('/')
        SecretReference      = $ref
        PathMap              = $map
        SkipCertificateCheck = $false
    }
}

function Get-ImmichConfig {
    <#
    .SYNOPSIS
    The persisted Immich config, or the defaults this environment implies.

    .DESCRIPTION
    Returns the config written by Connect-Immich when it exists. When it does
    not, returns Get-ImmichDefaultConfig rather than throwing, so a Find-*
    cmdlet works without a connect step.

    Nothing is written to disk here. Auto-configuring is a convenience, not a
    silent side effect on the user's profile - Connect-Immich stays the only
    thing that persists anything.
    #>
    [CmdletBinding()]
    param()

    $path = Join-Path (Join-Path $HOME '.pwrimmich') 'config.json'
    if (Test-Path $path) {
        Write-Verbose "Reading config from '$path'."
        return (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json)
    }

    Get-ImmichDefaultConfig
}

function Get-ImmichApiKey {
    <#
    .SYNOPSIS
    Resolve the API key for a config, from 1Password or from the config itself.

    .DESCRIPTION
    Two storage modes:

      SecretReference  an op:// reference, resolved by PwrOnePass, which caches
                       it so the unlock is paid once per machine. Nothing is
                       written here. This is the default.

      ApiKey           the key in plaintext in config.json, as PwrHass stores
                       its token. Only when Connect-Immich was given -ApiKey.

    Neither form is ever echoed.

    -Force bypasses PwrOnePass's cache, which is what the 401 retry uses.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Config,

        [switch]$Force
    )

    $hasReference = $Config.PSObject.Properties.Name -contains 'SecretReference' -and $Config.SecretReference
    $hasInlineKey = $Config.PSObject.Properties.Name -contains 'ApiKey' -and $Config.ApiKey

    if ($hasReference) {
        Write-Verbose "Resolving the API key from '$($Config.SecretReference)' via PwrOnePass."
        return (Get-OnePassSecret -Reference $Config.SecretReference -Force:$Force)
    }

    if ($hasInlineKey) {
        Write-Verbose 'Using the API key stored in config.json.'
        return $Config.ApiKey
    }

    throw 'The Immich config carries neither an ApiKey nor a SecretReference. Run Connect-Immich.'
}

function Clear-ImmichCachedKey {
    <#
    .SYNOPSIS
    Forget the cached API key for this config, if it came from 1Password.

    .DESCRIPTION
    Used by the 401 retry. A plaintext key in config.json has no cache to
    clear, so this is a no-op for that mode - and must be, rather than an
    error, because the retry path should not care which mode is in use.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Config
    )

    if ($Config.PSObject.Properties.Name -contains 'SecretReference' -and $Config.SecretReference) {
        Clear-OnePassSecret -Reference $Config.SecretReference -Confirm:$false
        Write-Verbose "Cleared the cached secret for '$($Config.SecretReference)'."
    }
}

function New-ImmichRequestHeader {
    <#
    .SYNOPSIS
    Build the auth header for an Immich API call.

    .PARAMETER Force
    Bypass the credential cache - used by the 401 retry, where the cached key
    is the suspect.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Config,

        [switch]$Force
    )

    @{ 'x-api-key' = (Get-ImmichApiKey -Config $Config -Force:$Force) }
}

function Test-ImmichUnauthorized {
    <#
    .SYNOPSIS
    True when an error record is an HTTP 401 from Immich.

    .DESCRIPTION
    Distinguishes "the key is wrong" from every other failure, so only the
    former invalidates the cache. A network blip must not throw away a good
    cached key and trigger a 1Password prompt.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ErrorRecord
    )

    $response = $ErrorRecord.Exception.Response
    if ($response -and $response.StatusCode) {
        return ([int]$response.StatusCode -eq 401)
    }
    return $false
}
