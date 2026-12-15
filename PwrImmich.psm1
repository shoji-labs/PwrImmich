# How many matches Find-ImmichAsset returns when the caller gives no -First.
# Not unbounded, because content search ranks the entire library rather than
# producing a finite result set - see the note in Find-ImmichAsset.
$script:ImmichDefaultFirst = 100

# Internal helpers first. Dot-sourced and NOT exported - they are the config
# contract between Connect-Immich and the query cmdlets, not a public surface.
. "$PSScriptRoot\ImmichConfig.ps1"

$functions = @(
    'Connect-Immich'
    'Find-ImmichAsset'
)
foreach ($fn in $functions) { . "$PSScriptRoot\$fn.ps1" }
Export-ModuleMember -Function $functions
