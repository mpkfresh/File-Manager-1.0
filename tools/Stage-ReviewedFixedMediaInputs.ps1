#Requires -Version 7.0
<#
Stage seven exact fixed-input media DLLs for a hosted review run. This tool
does not grant release approval, build a package, or upload an artifact.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ArchivePath,
    [Parameter(Mandatory)][string]$SourceArchivePath,
    [Parameter(Mandatory)][string]$ReviewManifestPath,
    [Parameter(Mandatory)][string]$OutputRoot
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$archiveHash = 'A6DFCB256E59C378C1C7A6E216A72F5F5B904B795BB1C67EAB6209FC2CCE5FD6'
$archiveBytes = 9397242L
$sourceHash = '863E7ECC14049231C8E9B3473D0D93DA4FCB2C236FB442B04E291705FCD81522'
$sourceBytes = 27662277L
$reviewHash = '9877DC7724EB903476F27F4DFCC837E0EED5FAFDB525A0B726760BE5FA2F6390'
$sourceCommit = 'ddcf746705781230c7acaf35101cd9dfe7f0df9b'
$expectedNames = @('avcodec-61.dll', 'avformat-61.dll', 'avutil-59.dll',
    'swresample-5.dll', 'swscale-8.dll', 'Qt6Multimedia.dll',
    'multimedia/ffmpegmediaplugin.dll')

function Assert-OrdinaryFile([string]$Path, [long]$ExpectedBytes, [string]$ExpectedHash) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item -isnot [IO.FileInfo] -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or
            ($ExpectedBytes -ge 0 -and $item.Length -ne $ExpectedBytes) -or
            (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash -ine $ExpectedHash) {
        throw 'A fixed media review input is missing, linked or changed.'
    }
    return $item
}
$archive = Assert-OrdinaryFile $ArchivePath $archiveBytes $archiveHash
$null = Assert-OrdinaryFile $SourceArchivePath $sourceBytes $sourceHash
$manifestItem = Assert-OrdinaryFile $ReviewManifestPath -1 $reviewHash
$review = Get-Content -LiteralPath $manifestItem.FullName -Raw | ConvertFrom-Json
if ($review.schema -cne 'file-manager-fixed-media-public-source-review-v1' -or
        $review.status -cne 'review-only-public-source-bound' -or
        $review.releaseApproved -ne $false -or $review.runtimePassed -ne $false -or
        $review.packageBuilt -ne $false -or $review.sourceCommit -cne $sourceCommit -or
        $review.mediaArchiveSha256 -ine $archiveHash -or
        $review.sourceArchiveSha256 -ine $sourceHash -or
        $review.ffmpegHlsPatchSha256 -ine
            '86F6C5A61D395B28D5AF1D5CA8E85BF655D2AA3D9E39EF9B2F27F76A4D5DE02F') {
    throw 'The fixed media review manifest has an unexpected status or source.'
}
$entries = @($review.mediaFiles.PSObject.Properties)
if ($entries.Count -ne 7 -or
        (@($entries.Name | Sort-Object) -join '|') -cne
        (@($expectedNames | Sort-Object) -join '|')) {
    throw 'The fixed media review manifest must name exactly seven files.'
}
foreach ($entry in $entries) {
    if ($entry.Value.sha256 -cnotmatch '^[A-F0-9]{64}$' -or
            [long]$entry.Value.bytes -le 0) {
        throw 'The fixed media review manifest contains an invalid file.'
    }
}
$output = [IO.Path]::GetFullPath($OutputRoot).TrimEnd('\')
if (Test-Path -LiteralPath $output) { throw 'The fixed media output root must be fresh.' }
$parent = Get-Item -LiteralPath (Split-Path -Parent $output) -Force -ErrorAction Stop
if ($parent -isnot [IO.DirectoryInfo] -or
        ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
    throw 'The fixed media output parent is not an ordinary directory.'
}

Add-Type -AssemblyName System.IO.Compression
$zip = [IO.Compression.ZipFile]::OpenRead($archive.FullName)
try {
    $zipEntries = @($zip.Entries)
    if ($zipEntries.Count -ne 7 -or
            (@($zipEntries.FullName | Sort-Object) -join '|') -cne
            (@($expectedNames | Sort-Object) -join '|')) {
        throw 'The fixed media archive contains unexpected entries.'
    }
    foreach ($entry in $zipEntries) {
        $file = $review.mediaFiles.PSObject.Properties[$entry.FullName].Value
        if ($entry.FullName.StartsWith('/') -or $entry.FullName.Contains('..') -or
                $entry.FullName.Contains('\') -or $entry.Length -ne [long]$file.bytes -or
                (($entry.ExternalAttributes -shr 16) -band 0xFFFF) -ne 0x81A4) {
            throw 'A fixed media archive entry has an unsafe path, type or size.'
        }
    }
    New-Item -ItemType Directory -Path $output -ErrorAction Stop | Out-Null
    $stage = Join-Path $output 'seven-media-stage'
    $reports = Join-Path $output 'reports'
    New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
    New-Item -ItemType Directory -Path $reports -ErrorAction Stop | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $stage 'multimedia') -ErrorAction Stop | Out-Null
    $mediaHashes = [ordered]@{}
    foreach ($entry in $zipEntries) {
        $destination = Join-Path $stage $entry.FullName.Replace('/', '\')
        $sourceStream = $entry.Open()
        $targetStream = [IO.File]::Create($destination)
        try { $sourceStream.CopyTo($targetStream) }
        finally { $targetStream.Dispose(); $sourceStream.Dispose() }
        $expectedHash = [string]$review.mediaFiles.PSObject.Properties[$entry.FullName].Value.sha256
        if ((Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash -ine $expectedHash) {
            throw "A staged fixed media file differs: $($entry.FullName)"
        }
        $mediaHashes[$entry.FullName] = $expectedHash
    }
} finally {
    $zip.Dispose()
}
$result = [ordered]@{
    schema = 'file-manager-reviewed-fixed-media-input-v1'
    status = 'review-only-fixed-input'
    releaseApproved = $false
    runtimePassed = $false
    packageBuilt = $false
    uploaded = $false
    sourceCommit = $sourceCommit
    inputArchiveSha256 = $archiveHash
    sourceArchiveSha256 = $sourceHash
    reviewManifestSha256 = $reviewHash
    mediaFiles = $mediaHashes
}
$resultPath = Join-Path $reports 'media-input-result.json'
$result | ConvertTo-Json -Depth 5 |
    Set-Content -LiteralPath $resultPath -Encoding utf8NoBOM
Write-Output ($result | ConvertTo-Json -Depth 5 -Compress)
