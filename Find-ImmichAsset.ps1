function Find-ImmichAsset {
    <#
    .SYNOPSIS
    Search Immich and return the original files on the file share as FileInfo objects.

    .DESCRIPTION
    Returns one flat object per match:

      File          System.IO.FileInfo for the original on the share. This IS
                    the mapped path - FullName, Length, DirectoryName and
                    LastWriteTime come from it, and Copy-Item, Get-FileHash and
                    exiftool all take it directly. Empty when the original is
                    not on the share.

      FileName TakenAt Type People Camera Lens Place City State Country
      Description SizeBytes Width Height Duration IsFavorite IsArchived
      IsOffline Checksum Id OriginalPath LibraryId OwnerId

    There is no MappedPath property: a FileInfo already carries the path, and a
    string beside it would be a second source of truth for the same fact.

    SizeBytes is kept alongside File.Length on purpose - it is what Immich
    recorded, not what is on disk now, so comparing them finds originals that
    have changed since they were indexed.

    SEARCH IS BY IMAGE CONTENT BY DEFAULT, using the CLIP index - 'red bicycle'
    finds photographs of one, whatever the file is called. Pass -ByFileName to
    match the original file name instead. With no -Query at all it returns the
    newest assets, which is the cheapest way to check the path map still
    resolves.

    Every result is stat'ed on the share to build its FileInfo, so the share is
    touched once per emitted match. Results stream as they resolve, so a
    downstream Select-Object -First stops the pipeline without fetching further
    pages - which is why there is no bespoke limit parameter.

    Paging is -First and -Skip, from SupportsPaging.

    With no -First it returns the top 100 rather than everything. Content
    search has no bounded result set - CLIP ranks every asset in the library,
    so Immich pages until the library runs out, and with one share stat per
    match that is minutes of SMB traffic. Pass -First explicitly for more.

    -IncludeTotalCount cannot be answered: Immich's search response carries a
    `total` that counts the current page, not the matches, so there is no
    overall figure to report. Passing it warns and is ignored.

    Assets with no file on the share are DROPPED with a warning: assets
    uploaded through Immich live on its own library volume, and transcoded
    videos under /usr/src/app/upload have no original there either. Pass
    -IncludeMissing to keep them, with File empty and Immich populated - that
    is how you find path-map drift, where a run reports everything missing.

    .PARAMETER Query
    What to search for. Image content by default; a file-name substring with
    -ByFileName.

    .PARAMETER ByFileName
    Match the original file name instead of image content.

    .PARAMETER Detailed
    Populate Immich.People with recognised faces, and take exif from the
    richer per-asset response.

    This costs ONE EXTRA REQUEST PER ASSET, which is why it is opt-in. Immich's
    search endpoints accept a withPeople flag and return a people field, but
    never fill it in - the same asset yields three named faces from
    /api/assets/{id} and an empty list from /api/search/*. Only the per-asset
    endpoint has them.

    Needs the API key to hold 'person.read'. Without it Immich returns an empty
    list rather than an error, so this warns when nothing comes back.

    .PARAMETER TakenAfter
    Only assets taken on or after this date.

    .PARAMETER TakenBefore
    Only assets taken on or before this date.

    .PARAMETER Type
    Restrict to IMAGE or VIDEO.

    .PARAMETER Limit
    Maximum assets to consider. Defaults to 100.

    .PARAMETER IncludeMissing
    Keep assets that have no file on the share, with File empty.

    .EXAMPLE
    Find-ImmichAsset 'sailboat at sunset'

    .EXAMPLE
    Find-ImmichAsset 'IMG_0001' -ByFileName

    .EXAMPLE
    # File is a real FileInfo, so it pipes straight into file cmdlets
    Find-ImmichAsset 'birthday cake' | ForEach-Object { $_.File } | Get-FileHash
    Find-ImmichAsset 'the dog' -First 20 | ForEach-Object { $_.File } |
        Copy-Item -Destination D:\export

    .EXAMPLE
    # Everything is on one object
    Find-ImmichAsset 'beach' -Detailed |
        Select-Object FileName, TakenAt, Place, @{n='People';e={$_.People -join ', '}}

    .EXAMPLE
    # Originals that changed since Immich indexed them
    Find-ImmichAsset -First 200 |
        Where-Object { $_.File -and $_.SizeBytes -ne $_.File.Length }

    .EXAMPLE
    # Path-map drift, or originals deleted from the share
    Find-ImmichAsset -First 50 -IncludeMissing | Where-Object { -not $_.File }

    .LINK
    https://shoji-labs.github.io/docs/pwrimmich/find-immichasset
    #>
    # SupportsPaging gives -First, -Skip and -IncludeTotalCount for free, which
    # is what a PowerShell caller expects instead of a bespoke -Limit. Results
    # are also streamed rather than collected, so `| Select-Object -First 5`
    # stops the pipeline after five and no further pages are fetched.
    [CmdletBinding(SupportsPaging, HelpUri = 'https://shoji-labs.github.io/docs/pwrimmich/find-immichasset')]
    param(
        [Parameter(Position = 0)]
        [string]$Query,

        [switch]$ByFileName,

        [switch]$Detailed,

        [datetime]$TakenAfter,

        [datetime]$TakenBefore,

        [ValidateSet('IMAGE', 'VIDEO')]
        [string]$Type,

        [switch]$IncludeMissing
    )

    begin {
        # Auto-connects: the config Connect-Immich persisted, or the defaults
        # this environment implies, so no setup step is required.
        $cfg = Get-ImmichConfig

        # Resolved once per call, not per page or per asset. With a 1Password
        # reference this may prompt the first time on a machine, then comes
        # from the cache.
        $headers = New-ImmichRequestHeader -Config $cfg

        # Longest prefix first, so a nested mapping resolves to the most
        # specific entry no matter what order it was declared in.
        $prefixes = @(
            $cfg.PathMap.PSObject.Properties |
                Sort-Object { $_.Name.Length } -Descending
        )
        Write-Verbose "Path map has $($prefixes.Count) prefix(es)."

        function ConvertTo-SharePath {
            [CmdletBinding()]
            param([string]$ImmichPath)

            if (-not $ImmichPath) { return $null }

            foreach ($prefix in $prefixes) {
                if ($ImmichPath.StartsWith($prefix.Name, [StringComparison]::OrdinalIgnoreCase)) {
                    $relative = $ImmichPath.Substring($prefix.Name.Length).TrimStart('/')
                    # The wire format is POSIX, the destination is UNC. This is
                    # the one place a literal separator swap is correct, and it
                    # is why Join-Path is not used: the UNC root already
                    # carries backslashes and $relative may be several levels.
                    $native = $relative -replace '/', '\'
                    return ($prefix.Value.TrimEnd('\') + '\' + $native)
                }
            }
            return $null
        }
    }

    process {
        # Content search is the default. It needs something to match, so with
        # no query fall back to metadata search, which with no filters returns
        # the newest assets.
        $useSmart = -not $ByFileName -and [bool]$Query
        $endpoint = if ($useSmart) { '/api/search/smart' } else { '/api/search/metadata' }
        Write-Verbose "Searching via '$endpoint'."

        $first = $PSCmdlet.PagingParameters.First
        $skip  = $PSCmdlet.PagingParameters.Skip

        # SupportsPaging means "no -First" = everything, which is the right
        # default for a bounded result set. CONTENT SEARCH HAS NO BOUNDED
        # RESULT SET: CLIP ranks every asset in the library by similarity, so
        # Immich keeps handing out pages until the library is exhausted. With
        # ~340k assets and one share stat each, unbounded is minutes of SMB
        # traffic for a question the caller almost certainly wanted the top of.
        #
        # So an unspecified -First becomes 100, and says so. Pass -First
        # explicitly for more.
        if ($first -eq [uint64]::MaxValue) {
            $first = [uint64]$script:ImmichDefaultFirst
            Write-Verbose "No -First given; returning the top $first. Content search ranks the whole library, so there is no natural end to page to."
        }
        Write-Verbose "Paging: skip $skip, first $first."

        if ($PSCmdlet.PagingParameters.IncludeTotalCount) {
            # Immich's search response carries `total`, but it is the count
            # within the page, not the match count - a 2-item page reports
            # total=2 while nextPage says there is more. There is no overall
            # count to report, so say that rather than emit a confident wrong
            # number.
            Write-Warning 'Immich''s search API reports only a per-page total, not an overall match count, so -IncludeTotalCount cannot be answered. Ignoring it.'
        }

        $page = 1
        # One auth retry per call, so a persistently rejected key fails rather
        # than looping against the API.
        $retriedAuth = $false

        # Counted, not collected: each asset is emitted as it is resolved so a
        # downstream Select-Object -First can stop the pipeline before the next
        # page is ever requested.
        $seen = 0
        $emitted = 0
        $missing = 0
        # Immich API keys are permission-scoped. A key without person.read
        # returns an empty people list rather than an error, so -Detailed would
        # silently show blank People for every asset. Track whether any came
        # back and say so once at the end - a missing permission should not
        # look like "nobody is in these photos".
        $sawPeople = $false
        $detailErrors = 0

        while ($emitted -lt $first) {
            # Ask for no more than could still be needed. Guarded against
            # overflow because an unbounded -First is [uint64]::MaxValue.
            $pageSize = 250
            if ($first -ne [uint64]::MaxValue) {
                $stillNeeded = ($skip + $first) - $seen
                if ($stillNeeded -lt $pageSize) { $pageSize = [int]$stillNeeded }
            }
            if ($pageSize -le 0) { break }

            $body = @{
                withExif = $true
                page     = $page
                size     = $pageSize
            }
            # No withPeople here. The search DTO accepts it and the response
            # carries a `people` field, but search never populates it - the
            # same asset returns three named faces from /api/assets/{id} and an
            # empty list from /api/search/*. Sending it looks like it works and
            # silently returns nothing, so -Detailed fetches per asset below.
            if ($Query) {
                if ($useSmart) { $body['query'] = $Query }
                else           { $body['originalFileName'] = $Query }
            }
            if ($PSBoundParameters.ContainsKey('TakenAfter'))  { $body['takenAfter']  = $TakenAfter.ToUniversalTime().ToString('o') }
            if ($PSBoundParameters.ContainsKey('TakenBefore')) { $body['takenBefore'] = $TakenBefore.ToUniversalTime().ToString('o') }
            if ($Type) { $body['type'] = $Type }

            $callParams = @{
                Uri         = "$($cfg.BaseUrl)$endpoint"
                Method      = 'POST'
                Headers     = $headers
                ContentType = 'application/json'
                Body        = ($body | ConvertTo-Json -Depth 5 -Compress)
                TimeoutSec  = 60
            }
            if ($cfg.SkipCertificateCheck) { $callParams.SkipCertificateCheck = $true }

            Write-Verbose "Requesting page $page (size $($body.size))."
            try {
                $response = Invoke-RestMethod @callParams
            }
            catch {
                # A 401 means the key is wrong, and the likeliest reason is a
                # cached key that has since been rotated. Throw the cache away,
                # resolve once, retry - so a rotation costs one failed request
                # rather than a broken cmdlet. Any other failure is reported
                # as-is: a network blip must not discard a good key and trigger
                # an unlock prompt.
                if ((Test-ImmichUnauthorized -ErrorRecord $_) -and -not $retriedAuth) {
                    Write-Verbose 'Immich returned 401; discarding the cached key and resolving again.'
                    Clear-ImmichCachedKey -Config $cfg
                    $headers = New-ImmichRequestHeader -Config $cfg -Force
                    $callParams.Headers = $headers
                    $retriedAuth = $true
                    continue
                }

                $detail = ''
                if ($_.ErrorDetails -and $_.ErrorDetails.Message) {
                    $detail = " Body: $($_.ErrorDetails.Message)"
                }
                throw "Search failed: $($_.Exception.Message).${detail}"
            }

            $items = @($response.assets.items)
            Write-Verbose "Page $page returned $($items.Count) asset(s)."
            if ($items.Count -eq 0) { break }

            foreach ($asset in $items) {
                $seen++
                if ($seen -le $skip) { continue }
                if ($emitted -ge $first) { break }
            $takenAt = $null
            if ($asset.exifInfo -and $asset.exifInfo.dateTimeOriginal) {
                $takenAt = [datetime]$asset.exifInfo.dateTimeOriginal
            }
            elseif ($asset.fileCreatedAt) {
                $takenAt = [datetime]$asset.fileCreatedAt
            }

            $uncPath = ConvertTo-SharePath -ImmichPath $asset.originalPath

            $file = $null
            if ($uncPath) {
                $file = Get-Item -LiteralPath $uncPath -ErrorAction SilentlyContinue
            }

            if (-not $file) {
                $missing++
                if (-not $IncludeMissing) { continue }
            }

            $exif = $asset.exifInfo

            # -Detailed first, because the per-asset endpoint is the richer
            # source: it carries the people that search never populates, and
            # its exif supersedes the search response's. Everything below is
            # then derived from the best exif available.
            $people = @()
            if ($Detailed) {
                try {
                    $detailParams = @{
                        Uri        = "$($cfg.BaseUrl)/api/assets/$($asset.id)"
                        Headers    = $headers
                        TimeoutSec = 30
                    }
                    if ($cfg.SkipCertificateCheck) { $detailParams.SkipCertificateCheck = $true }
                    $full = Invoke-RestMethod @detailParams

                    $people = @($full.people | Where-Object { $_.name } | ForEach-Object { $_.name })
                    if ($full.exifInfo) { $exif = $full.exifInfo }
                }
                catch {
                    $detailErrors++
                    Write-Verbose "Could not fetch detail for $($asset.id): $($_.Exception.Message)"
                }
            }
            if ($people.Count -gt 0) { $sawPeople = $true }

            $camera = $null
            if ($exif -and ($exif.make -or $exif.model)) {
                $camera = (@($exif.make, $exif.model) | Where-Object { $_ }) -join ' '
            }
            $place = $null
            if ($exif) {
                $place = (@($exif.city, $exif.state, $exif.country) | Where-Object { $_ }) -join ', '
            }

            # Pulled into variables rather than inline `if` expressions: a
            # parenthesised statement used as an argument is PS7-only, and this
            # module declares PowerShellVersion 5.1.
            $lens = $null; $description = $null; $sizeBytes = $null
            $width = $null; $height = $null
            if ($exif) {
                $lens        = $exif.lensModel
                $description = $exif.description
                $sizeBytes   = $exif.fileSizeInByte
                $width       = $exif.exifImageWidth
                $height      = $exif.exifImageHeight
            }

            # One flat object. `File` IS the mapped path - a FileInfo carries
            # FullName, Length, DirectoryName and LastWriteTime, so a separate
            # MappedPath string beside it would be a second source of truth
            # for the same fact.
            #
            # SizeBytes stays even though File.Length exists: it is what Immich
            # recorded, not what is on disk now, and comparing the two is how a
            # changed original shows up.
            [pscustomobject]@{
                PSTypeName   = 'PwrImmich.Asset'
                File         = $file
                FileName     = $asset.originalFileName
                TakenAt      = $takenAt
                Type         = $asset.type
                People       = $people
                Camera       = $camera
                Lens         = $lens
                Place        = $place
                City         = $(if ($exif) { $exif.city } else { $null })
                State        = $(if ($exif) { $exif.state } else { $null })
                Country      = $(if ($exif) { $exif.country } else { $null })
                Description  = $description
                SizeBytes    = $sizeBytes
                Width        = $width
                Height       = $height
                Duration     = $asset.duration
                IsFavorite   = [bool]$asset.isFavorite
                IsArchived   = [bool]$asset.isArchived
                IsOffline    = [bool]$asset.isOffline
                Checksum     = $asset.checksum
                Id           = $asset.id
                OriginalPath = $asset.originalPath
                LibraryId    = $asset.libraryId
                OwnerId      = $asset.ownerId
                }

                $emitted++
            }

            if (-not $response.assets.nextPage) {
                Write-Verbose 'No further pages.'
                break
            }
            $page = [int]$response.assets.nextPage
        }

        Write-Verbose "Emitted $emitted asset(s) after seeing $seen."

        if ($detailErrors -gt 0) {
            Write-Warning "$detailErrors asset detail request(s) failed, so People and the richer metadata are incomplete. Re-run with -Verbose for the reason."
        }
        elseif ($Detailed -and -not $sawPeople -and $emitted -gt 0) {
            Write-Warning "-Detailed found no named faces in any match. If that is surprising, check the API key holds the 'person.read' permission - without it Immich returns an empty people list rather than an error."
        }

        if ($missing -gt 0 -and -not $IncludeMissing) {
            Write-Warning "$missing match(es) had no file on the share and were dropped. Immich-uploaded assets and transcoded videos live on the server's own volume. Re-run with -IncludeMissing to see them; if everything is missing, the PathMap from Connect-Immich is out of date."
        }
    }
}
