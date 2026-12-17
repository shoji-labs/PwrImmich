#
# Module manifest for module 'PwrImmich'
#

@{

RootModule = 'PwrImmich.psm1'

# Version number of this module.
ModuleVersion = '0.1.0' # x-release-please-version

GUID = 'f3a7c9d1-5b2e-4c6a-8d9f-1e4b7a2c5d8e'

# From $env:GitHubEmail, set in PSModules/profile.ps1 - the one identity variable
# this environment defines. Not hardcoded, so the manifest carries no personal
# address in the repository.
Author = 'Shoji Labs'
CompanyName = 'Shoji Labs'
Copyright = 'Copyright (C) 2026 Shoji Labs'

Description = 'PowerShell client for Immich. Persists base URL, API key and an Immich-to-UNC path map under ~/.pwrimmich, and returns search results already mapped to the original files on the share.'

PowerShellVersion = '5.1'

FunctionsToExport = @(
    'Connect-Immich',
    'Find-ImmichAsset'
)

# Credential handling lives in PwrOnePass: this module persists an op://
# reference and never a secret. Clearing a cached key is Clear-OnePassSecret
# there, not a cmdlet here.
RequiredModules = @('PwrOnePass')

CmdletsToExport = @()
VariablesToExport = @()
AliasesToExport = @()

FormatsToProcess = @('PwrImmich.format.ps1xml')

FileList = 'README.md', 'PwrImmich.format.ps1xml', 'ImmichConfig.ps1', 'skills/pwrimmich-search/SKILL.md'

PrivateData = @{
    PSData = @{
        Tags = 'immich','photos','rest','search','smb'
        ProjectUri = 'https://github.com/shoji-labs/PwrImmich'
        LicenseUri = 'https://github.com/shoji-labs/PwrImmich/blob/main/LICENSE'
    }
}

}
