function Connect-Immich {
    <#
    .SYNOPSIS
    Persist Immich base URL, credential location and the Immich-to-UNC path map
    under ~/.pwrimmich.

    .DESCRIPTION
    Writes a JSON config to "$HOME/.pwrimmich/config.json" so Find-ImmichAsset
    can authenticate and translate paths without prompting.

    Two ways to supply the credential:

      -OnePasswordItem  stores an op:// REFERENCE, not the key. The key is read
                        with `op read` on each cmdlet call and never written to
                        disk. Preferred.

      -ApiKey           stores the key in plaintext in config.json, as PwrHass
                        stores its token. Use when `op` is unavailable.

    .PARAMETER BaseUrl
    Root URL of the Immich instance, including scheme.
    Example: 'https://photos.example.com'.

    .PARAMETER OnePasswordItem
    1Password item title or id holding the API key. Combined with
    -OnePasswordVault and -OnePasswordField into an op:// reference.

    .PARAMETER OnePasswordVault
    Vault holding the item. Defaults to 'Private'.

    .PARAMETER OnePasswordField
    Field holding the key. Defaults to 'API_KEY'.

    .PARAMETER ApiKey
    An Immich API key (Account Settings -> API Keys in the Immich web UI),
    stored in plaintext.

    .PARAMETER PathMap
    Ordered map of Immich container path prefix -> UNC prefix, used to turn an
    asset's originalPath into a path you can open. Defaults to the JSON object in
    $env:PWRIMMICH_PATH_MAP, else no mapping.

    An asset whose originalPath matches no prefix is still returned, with
    OnShare false and Path empty - assets uploaded through Immich live on the
    server's own library volume and genuinely have no UNC counterpart, so
    inventing one would be worse than admitting it.

    Longest prefix wins, so a nested mapping behaves as you would expect
    regardless of the order you declare it in.

    .PARAMETER SkipCertificateCheck
    Skip TLS validation. Persisted in config.

    .EXAMPLE
    Connect-Immich -BaseUrl 'https://photos.example.com' -OnePasswordItem 'immich-api'

    .EXAMPLE
    Connect-Immich -BaseUrl 'https://photos.example.com' -ApiKey $key

    .EXAMPLE
    Connect-Immich -BaseUrl 'https://photos.example.com' -OnePasswordItem 'immich-api' -PathMap @{
        '/mnt/media/photos' = '\\nas\Photos'
    }

    .LINK
    https://shoji-labs.github.io/docs/pwrimmich/connect-immich
    #>
    [CmdletBinding(DefaultParameterSetName = 'OnePassword', HelpUri = 'https://shoji-labs.github.io/docs/pwrimmich/connect-immich')]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$BaseUrl,

        [Parameter(Mandatory, ParameterSetName = 'OnePassword')]
        [ValidateNotNullOrEmpty()]
        [string]$OnePasswordItem,

        [Parameter(ParameterSetName = 'OnePassword')]
        [ValidateNotNullOrEmpty()]
        [string]$OnePasswordVault = 'Private',

        [Parameter(ParameterSetName = 'OnePassword')]
        [ValidateNotNullOrEmpty()]
        [string]$OnePasswordField = 'API_KEY',

        [Parameter(Mandatory, ParameterSetName = 'ApiKey')]
        [ValidateNotNullOrEmpty()]
        [string]$ApiKey,

        [hashtable]$PathMap,

        [switch]$SkipCertificateCheck
    )

    if (-not $PathMap) {
        Write-Verbose 'No -PathMap given; using PWRIMMICH_PATH_MAP.'
        $PathMap = Get-ImmichDefaultPathMap
    }

    $dir = Join-Path $HOME '.pwrimmich'
    if (-not (Test-Path $dir)) {
        Write-Verbose "Creating config dir '$dir'."
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        if ($IsLinux -or $IsMacOS) {
            & chmod 700 $dir
        }
    }

    $mapObject = [pscustomobject]@{}
    foreach ($key in $PathMap.Keys) {
        $mapObject | Add-Member -NotePropertyName $key -NotePropertyValue $PathMap[$key]
    }

    $cfg = [pscustomobject]@{
        BaseUrl              = $BaseUrl.TrimEnd('/')
        PathMap              = $mapObject
        SkipCertificateCheck = [bool]$SkipCertificateCheck
    }

    if ($PSCmdlet.ParameterSetName -eq 'OnePassword') {
        # A reference, not the secret. op:// is 1Password's own addressing
        # scheme, so this file stays shareable and the key has exactly one
        # home.
        $reference = "op://${OnePasswordVault}/${OnePasswordItem}/${OnePasswordField}"
        Write-Verbose "Storing the 1Password reference '${reference}'."
        $cfg | Add-Member -NotePropertyName 'SecretReference' -NotePropertyValue $reference
    }
    else {
        Write-Verbose 'Storing the API key in config.json.'
        $cfg | Add-Member -NotePropertyName 'ApiKey' -NotePropertyValue $ApiKey.Trim()
    }

    $path = Join-Path $dir 'config.json'
    Write-Verbose "Writing config to '$path'."
    $cfg | ConvertTo-Json -Depth 5 | Set-Content -NoNewline -Path $path

    if ($IsLinux -or $IsMacOS) {
        & chmod 600 $path
    }

    Write-Verbose "Verifying connectivity against '$($cfg.BaseUrl)/api/users/me'."
    try {
        $callParams = @{
            Uri        = "$($cfg.BaseUrl)/api/users/me"
            Headers    = (New-ImmichRequestHeader -Config $cfg)
            TimeoutSec = 15
        }
        if ($cfg.SkipCertificateCheck) { $callParams.SkipCertificateCheck = $true }
        $me = Invoke-RestMethod @callParams
        # Identity, not the credential.
        Write-Verbose ("Immich accepted the key as '{0}'." -f $me.email)
    }
    catch {
        Write-Warning "Config saved, but the key was not accepted: $($_.Exception.Message)"
    }
}
