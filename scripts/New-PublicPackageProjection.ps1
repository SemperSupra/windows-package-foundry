#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $InputPath,

    [Parameter(Mandatory)]
    [string] $OutputRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Require-Value {
    param([object] $Value, [string] $Name)
    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) {
        throw "Missing required public projection value: $Name"
    }
}

function Assert-Sha256 {
    param([string] $Value, [string] $Name)
    if ($Value -notmatch '^[0-9a-fA-F]{64}$') {
        throw "$Name must be a 64-character SHA-256 value."
    }
}

function Assert-GitSha {
    param([string] $Value, [string] $Name)
    if ($Value -notmatch '^[0-9a-fA-F]{40}$') {
        throw "$Name must be a 40-character Git commit SHA."
    }
}

function Quote-Yaml {
    param([string] $Value)
    return "'" + $Value.Replace("'", "''") + "'"
}

function Escape-Xml {
    param([string] $Value)
    return [System.Security.SecurityElement]::Escape($Value)
}

function Escape-Html {
    param([string] $Value)
    return [System.Net.WebUtility]::HtmlEncode($Value)
}

$resolvedInput = (Resolve-Path -LiteralPath $InputPath).Path
$model = Get-Content -LiteralPath $resolvedInput -Raw | ConvertFrom-Json

# The detail endpoint serializes the whole model. Close every object, including
# objects inside arrays, before creating any output. Optional keys end in ?.
function Assert-PublicShape($Value, [hashtable]$Shape) {
    if ($Value -isnot [pscustomobject]) { throw 'Unexpected public model object.' }
    $names = @($Value.PSObject.Properties.Name)
    foreach ($name in $names) {
        $key = if ($Shape.Keys -ccontains $name) { $name } else { ($name + "?") }
        if ($Shape.Keys -cnotcontains $key -or $name.EndsWith('?')) { throw 'Unexpected public model field.' }
        $item = $Value.$name
        $kind = $Shape[$key]
        if ($kind -is [hashtable]) {
            Assert-PublicShape $item $kind
        } elseif ($kind -is [array]) {
            if ($item -isnot [array]) { throw 'Unexpected public model list.' }
            foreach ($entry in $item) {
                if ($kind[0] -is [hashtable]) { Assert-PublicShape $entry $kind[0] }
                elseif ($entry -isnot [string]) { throw 'Unexpected public model list member.' }
            }
        } elseif ($kind -eq 'version') {
            if ($item -isnot [long] -and $item -isnot [int]) { throw 'Unexpected public model version.' }
        } elseif ($item -isnot [string]) { throw 'Unexpected public model scalar.' }
    }
    foreach ($key in $Shape.Keys) {
        if (!$key.EndsWith('?') -and $names -cnotcontains $key) { throw 'Missing public model field.' }
    }
}
Assert-PublicShape $model @{
    schemaVersion='version'
    package=@{
        slug=''
        identity=@{id=''; name=''; publisher=''; description=''; homepage=''; license=''; licenseUrl=''}
        release=@{version=''; tag=''; repository=''; sourceSha=''; sourceUrl=''; releaseUrl=''}
        state=@{provenance=''; lifecycle=''; promotion=''}
        'evidence?'=@{
            publicReleaseRunId=''; foundryActionRef=''; checksumManifestSha256=''
            provenanceAttestationUrl=''; sbomAttestationUrl=''
            clientLifecycle=@{repository=''; workflowRunId=''; workflowRunUrl=''; evidenceArtifactDigestSha256=''}
        }
        artifacts=@{
            installer=@{name=''; url=''; sha256=''; architecture=''; installerType=''; scope=''; silentArgs=''}
            portable=@{name=''; url=''; sha256=''}
        }
        clients=@{
            scoop=@{id=''; bin=@('')}
            winget=@{id=''; manifestVersion=''; artifact=''; nestedInstallerFiles=@(@{relativeFilePath=''; portableCommandAlias=''})}
            chocolatey=@{id=''; packageSourceUrl=''; 'iconUrl?'=''; tags=''}
        }
    }
}

if ($model.schemaVersion -ne 1) {
    throw 'Unsupported public package schemaVersion; expected 1.'
}

foreach ($pair in @(
    @($model.package.slug, 'package.slug'),
    @($model.package.identity.id, 'package.identity.id'),
    @($model.package.identity.name, 'package.identity.name'),
    @($model.package.identity.publisher, 'package.identity.publisher'),
    @($model.package.identity.description, 'package.identity.description'),
    @($model.package.identity.homepage, 'package.identity.homepage'),
    @($model.package.identity.license, 'package.identity.license'),
    @($model.package.identity.licenseUrl, 'package.identity.licenseUrl'),
    @($model.package.release.version, 'package.release.version'),
    @($model.package.release.tag, 'package.release.tag'),
    @($model.package.release.repository, 'package.release.repository'),
    @($model.package.release.sourceSha, 'package.release.sourceSha'),
    @($model.package.release.sourceUrl, 'package.release.sourceUrl'),
    @($model.package.release.releaseUrl, 'package.release.releaseUrl'),
    @($model.package.artifacts.installer.url, 'package.artifacts.installer.url'),
    @($model.package.artifacts.installer.sha256, 'package.artifacts.installer.sha256'),
    @($model.package.artifacts.installer.architecture, 'package.artifacts.installer.architecture'),
    @($model.package.artifacts.installer.installerType, 'package.artifacts.installer.installerType'),
    @($model.package.artifacts.installer.scope, 'package.artifacts.installer.scope'),
    @($model.package.artifacts.installer.silentArgs, 'package.artifacts.installer.silentArgs'),
    @($model.package.artifacts.portable.url, 'package.artifacts.portable.url'),
    @($model.package.artifacts.portable.sha256, 'package.artifacts.portable.sha256'),
    @($model.package.clients.scoop.id, 'package.clients.scoop.id'),
    @($model.package.clients.winget.id, 'package.clients.winget.id'),
    @($model.package.clients.winget.artifact, 'package.clients.winget.artifact'),
    @($model.package.clients.chocolatey.id, 'package.clients.chocolatey.id'),
    @($model.package.clients.chocolatey.packageSourceUrl, 'package.clients.chocolatey.packageSourceUrl'),
    @($model.package.clients.chocolatey.tags, 'package.clients.chocolatey.tags')
)) {
    Require-Value -Value $pair[0] -Name $pair[1]
}

Assert-GitSha -Value ([string]$model.package.release.sourceSha) -Name 'package.release.sourceSha'
Assert-Sha256 -Value ([string]$model.package.artifacts.installer.sha256) -Name 'package.artifacts.installer.sha256'
Assert-Sha256 -Value ([string]$model.package.artifacts.portable.sha256) -Name 'package.artifacts.portable.sha256'

if ($model.package.state.provenance -ne 'approved' -or
    $model.package.state.lifecycle -ne 'approved' -or
    $model.package.state.promotion -ne 'approved') {
    throw 'Installable projection denied: provenance, lifecycle, and promotion must all be approved.'
}

if ($model.package.artifacts.installer.url -notmatch '^https://github\.com/[^/]+/[^/]+/releases/download/') {
    throw 'Installer URL must be an immutable GitHub Release download URL.'
}
if ($model.package.artifacts.portable.url -notmatch '^https://github\.com/[^/]+/[^/]+/releases/download/') {
    throw 'Portable URL must be an immutable GitHub Release download URL.'
}

$slug = [string]$model.package.slug
$version = [string]$model.package.release.version
$wingetId = [string]$model.package.clients.winget.id
$scoopId = [string]$model.package.clients.scoop.id
$chocoId = [string]$model.package.clients.chocolatey.id
$wingetArtifact = [string]$model.package.clients.winget.artifact
if ($wingetArtifact -notin @('installer', 'portable')) {
    throw "package.clients.winget.artifact must be 'installer' or 'portable'."
}

# Identifiers are used in paths, native commands and rendered HTML. Reject
# traversal, controls, reserved Windows device names and trailing dots before output.
function Assert-SafeSegment([string] $Value, [string] $Pattern, [string] $Field) {
    if ($Value -notmatch $Pattern -or $Value.EndsWith('.') -or
        $Value -match '\A(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|\z)') {
        throw "Unsafe package identity or version: $Field."
    }
}
Assert-SafeSegment $slug '\A[A-Za-z0-9][A-Za-z0-9_-]*\z' 'slug'
Assert-SafeSegment $scoopId '\A[A-Za-z0-9][A-Za-z0-9_.-]*\z' 'Scoop id'
Assert-SafeSegment $chocoId '\A[A-Za-z0-9][A-Za-z0-9_.-]*\z' 'Chocolatey id'
Assert-SafeSegment $wingetId '\A[A-Za-z0-9][A-Za-z0-9_.-]*\z' 'WinGet id'
Assert-SafeSegment $version '\A[A-Za-z0-9][A-Za-z0-9_.+-]*\z' 'version'
$releaseRepo = [string]$model.package.release.repository
$releaseTag = [string]$model.package.release.tag
if ($releaseRepo -notmatch '\A[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*\z' -or
    $releaseTag -notmatch '\A[A-Za-z0-9][A-Za-z0-9_.+-]*\z' -or
    [string]$model.package.release.releaseUrl -cne "https://github.com/$releaseRepo/releases/tag/$releaseTag") {
    throw 'Release URL does not match the declared release identity.'
}
foreach ($artifact in @($model.package.artifacts.installer, $model.package.artifacts.portable)) {
    $artifactName = [string]$artifact.name
    Assert-SafeSegment $artifactName '\A[A-Za-z0-9][A-Za-z0-9_.+-]*\z' 'artifact name'
    if ([string]$artifact.url -cne "https://github.com/$releaseRepo/releases/download/$releaseTag/$artifactName") {
        throw 'Artifact URL does not match the declared release identity.'
    }
}

$pkg = $model.package
$sha = $pkg.release.sourceSha
$base = "https://github.com/$releaseRepo"
$choco = $pkg.clients.chocolatey
$sourcePattern = '\Ahttps://github\.com/([a-zA-Z0-9][a-zA-Z0-9_.-]*/[a-zA-Z0-9][a-zA-Z0-9_.-]*)/tree/main/chocolatey/packages/' + [regex]::Escape($chocoId) + '\z'
if ($choco.packageSourceUrl -cnotmatch $sourcePattern) { throw 'Unexpected public package source.' }
$foundry = $Matches[1]
if ($releaseRepo -match '-private(/|$)' -or $foundry -match '-private(/|$)' -or
    $pkg.identity.homepage -cne $base -or $pkg.release.sourceUrl -cne "$base/tree/$sha" -or
    $pkg.identity.licenseUrl -cnotmatch ('\A' + [regex]::Escape("$base/blob/$sha/") + '[A-Za-z0-9][A-Za-z0-9_.-]*\z') -or
    ($choco.PSObject.Properties['iconUrl'] -and $choco.iconUrl -cnotmatch ('\A' + [regex]::Escape("https://raw.githubusercontent.com/$releaseRepo/$sha/") + '[A-Za-z0-9_-]+\.png\z'))) {
    throw 'Unexpected public origin.'
}
if ($pkg.PSObject.Properties['evidence']) {
    $proof = $pkg.evidence
    $client = $proof.clientLifecycle
    $attestation = '\A' + [regex]::Escape("$base/attestations/") + '[0-9]+\z'
    if ($client.repository -cne $foundry -or $client.workflowRunId -notmatch '\A[0-9]+\z' -or
        $client.workflowRunUrl -cne "https://github.com/$foundry/actions/runs/$($client.workflowRunId)" -or
        $proof.publicReleaseRunId -notmatch '\A[0-9]+\z' -or $proof.foundryActionRef -notmatch '\A[a-f0-9]{40}\z' -or
        $proof.checksumManifestSha256 -notmatch '\A[a-f0-9]{64}\z' -or $client.evidenceArtifactDigestSha256 -notmatch '\A[a-f0-9]{64}\z' -or
        $proof.provenanceAttestationUrl -cnotmatch $attestation -or $proof.sbomAttestationUrl -cnotmatch $attestation) {
        throw 'Unexpected public evidence.'
    }
}
foreach ($field in @($pkg.identity.name, $pkg.identity.publisher, $pkg.identity.description, $pkg.identity.license,
                     $pkg.identity.id, $choco.tags, $pkg.artifacts.installer.silentArgs)) {
    if ($field -match '[\x00-\x1f]|://|[a-z0-9_.-]+-private\b|[A-Za-z]:[\\/]|@') {
        throw 'Unexpected public display metadata.'
    }
}
if ($pkg.artifacts.installer.silentArgs -notmatch '\A[-a-zA-Z0-9/ =._]+\z') {
    throw 'Unexpected installer arguments.'
}

# The detail JSON includes all clients, even fields unused by a specific
# installer mode. Check those before creating the first output directory.
function Assert-ArchivePath([string] $Path) {
    # Treat both Windows and ZIP separators consistently on every build host.
    foreach ($segment in ($Path -split '[\\/]')) {
        Assert-SafeSegment $segment '\A[\p{L}\p{Nd}_][\p{L}\p{M}\p{Nd}_.+ -]*(?<! )\z' 'archive path'
    }
}

$bin = @($pkg.clients.scoop.bin)
if ($bin.Count -eq 0) { throw 'Scoop projection requires at least one bin entry.' }
foreach ($binary in $bin) { Assert-ArchivePath $binary }

$manifestVersion = $pkg.clients.winget.manifestVersion
if ($manifestVersion -notmatch '\A[0-9]+\.[0-9]+\.[0-9]+\z') { throw 'Invalid WinGet manifest version.' }
$nested = @($pkg.clients.winget.nestedInstallerFiles)
if ($wingetArtifact -eq 'portable' -and $nested.Count -eq 0) {
    throw 'Portable WinGet projection requires clients.winget.nestedInstallerFiles.'
}
$aliases = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($entry in $nested) {
    Assert-ArchivePath $entry.relativeFilePath
    if ($wingetArtifact -eq 'portable' -and $entry.relativeFilePath -match '\.cmd\z') {
        throw 'WinGet portable entries cannot use a CMD launcher.'
    }
    Assert-SafeSegment $entry.portableCommandAlias '\A[A-Za-z0-9_][A-Za-z0-9_.+-]*\z' 'WinGet alias'
    if (!$aliases.Add($entry.portableCommandAlias)) { throw 'Duplicate WinGet alias.' }
}
foreach ($key in 'architecture', 'installerType', 'scope') {
    if ($pkg.artifacts.installer.$key -notmatch '\A[A-Za-z0-9][A-Za-z0-9_-]*\z') {
        throw 'Invalid installer metadata token.'
    }
}
if (Test-Path -LiteralPath $OutputRoot) { throw 'Public output requires a fresh destination.' }

# One derived interface description drives both the first-level catalog and
# the human instructions. Paths are explicit bring-up modes, not remote services.
$interfaces = @(
    [ordered]@{
        client = 'scoop'; label = 'Scoop'; mode = 'git-bucket'; artifact = 'portable'
        prerequisite = 'Add the reviewed Foundry Scoop bucket under the name semper-supra.'
        installCommand = "scoop install semper-supra/$scoopId"
        limitation = 'Requires an approved generated bucket.'
    },
    [ordered]@{
        client = 'winget'; label = 'WinGet'; mode = 'local-manifest'; artifact = $wingetArtifact
        prerequisite = 'Use a reviewed local Foundry checkout and enable local manifests as documented by WinGet.'
        installCommand = "winget install --manifest `"<foundry>/distribution/winget/$wingetId/$version/$wingetId.yaml`""
        limitation = 'Replace <foundry> with the local checkout path. This is not a WinGet REST source.'
    },
    [ordered]@{
        client = 'chocolatey'; label = 'Chocolatey'; mode = 'local-folder'; artifact = 'installer'
        prerequisite = 'Pack the reviewed generated Chocolatey source into a local package feed.'
        installCommand = "choco install $chocoId --source `"<foundry>/chocolatey/feed`""
        limitation = 'Replace <foundry> with the local checkout path. The local feed must exist; no remote HTTP feed is implied.'
    }
)

$paths = @(
    'catalog/v1/packages',
    'bucket',
    "distribution/winget/$wingetId/$version",
    "chocolatey/packages/$chocoId/tools",
    "site/packages/$slug"
)
foreach ($relative in $paths) {
    New-Item -ItemType Directory -Force -Path (Join-Path $OutputRoot $relative) | Out-Null
}

$modelJson = $model | ConvertTo-Json -Depth 20
Set-Content -LiteralPath (Join-Path $OutputRoot "catalog/v1/packages/$slug.json") -Value $modelJson -Encoding utf8NoBOM

$catalog = [ordered]@{
    schemaVersion = 1
    interfaceSchemaVersion = 1
    packages = @(
        [ordered]@{
            slug = $slug
            id = [string]$model.package.identity.id
            name = [string]$model.package.identity.name
            version = $version
            state = [ordered]@{
                provenance = [string]$model.package.state.provenance
                lifecycle = [string]$model.package.state.lifecycle
                promotion = [string]$model.package.state.promotion
            }
            detail = "packages/$slug.json"
            interfaces = $interfaces
        }
    )
}
Set-Content -LiteralPath (Join-Path $OutputRoot 'catalog/v1/catalog.json') -Value ($catalog | ConvertTo-Json -Depth 10) -Encoding utf8NoBOM

$scoop = [ordered]@{
    version = $version
    description = [string]$model.package.identity.description
    homepage = [string]$model.package.identity.homepage
    license = [string]$model.package.identity.license
    architecture = [ordered]@{
        '64bit' = [ordered]@{
            url = [string]$model.package.artifacts.portable.url
            hash = [string]$model.package.artifacts.portable.sha256
        }
    }
    bin = $bin
}
Set-Content -LiteralPath (Join-Path $OutputRoot "bucket/$scoopId.json") -Value ($scoop | ConvertTo-Json -Depth 10) -Encoding utf8NoBOM

$wingetLines = [System.Collections.Generic.List[string]]::new()
$wingetLines.Add("# yaml-language-server: `$schema=https://aka.ms/winget-manifest.singleton.$manifestVersion.schema.json")
$wingetLines.Add('')
$wingetLines.Add("PackageIdentifier: $(Quote-Yaml ([string]$wingetId))")
$wingetLines.Add("PackageVersion: $(Quote-Yaml $version)")
$wingetLines.Add("PackageLocale: 'en-US'")
$wingetLines.Add("Publisher: $(Quote-Yaml ([string]$model.package.identity.publisher))")
$wingetLines.Add("PackageName: $(Quote-Yaml ([string]$model.package.identity.name))")
$wingetLines.Add("License: $(Quote-Yaml ([string]$model.package.identity.license))")
$wingetLines.Add("ShortDescription: $(Quote-Yaml ([string]$model.package.identity.description))")

if ($wingetArtifact -eq 'portable') {
    $wingetLines.Add("InstallerType: 'zip'")
    $wingetLines.Add("NestedInstallerType: 'portable'")
    $wingetLines.Add('NestedInstallerFiles:')
    foreach ($entry in $nested) {
        $wingetLines.Add("- RelativeFilePath: $(Quote-Yaml ([string]$entry.relativeFilePath))")
        $wingetLines.Add("  PortableCommandAlias: $(Quote-Yaml ([string]$entry.portableCommandAlias))")
    }
    $wingetLines.Add('Installers:')
    $wingetLines.Add("- Architecture: $(Quote-Yaml ([string]$model.package.artifacts.installer.architecture))")
    $wingetLines.Add("  InstallerUrl: $(Quote-Yaml ([string]$model.package.artifacts.portable.url))")
    $wingetLines.Add("  InstallerSha256: $([string]$model.package.artifacts.portable.sha256)")
} else {
    $wingetLines.Add('Installers:')
    $wingetLines.Add("- Architecture: $(Quote-Yaml ([string]$model.package.artifacts.installer.architecture))")
    $wingetLines.Add("  InstallerType: $(Quote-Yaml ([string]$model.package.artifacts.installer.installerType))")
    $wingetLines.Add("  InstallerUrl: $(Quote-Yaml ([string]$model.package.artifacts.installer.url))")
    $wingetLines.Add("  InstallerSha256: $([string]$model.package.artifacts.installer.sha256)")
    $wingetLines.Add("  Scope: $(Quote-Yaml ([string]$model.package.artifacts.installer.scope))")
    $wingetLines.Add('  InstallerSwitches:')
    $wingetLines.Add("    Silent: $(Quote-Yaml ([string]$model.package.artifacts.installer.silentArgs))")
    $wingetLines.Add("    SilentWithProgress: $(Quote-Yaml ([string]$model.package.artifacts.installer.silentArgs))")
}
$wingetLines.Add("ManifestType: 'singleton'")
$wingetLines.Add("ManifestVersion: $manifestVersion")
$winget = $wingetLines -join "`n"
Set-Content -LiteralPath (Join-Path $OutputRoot "distribution/winget/$wingetId/$version/$wingetId.yaml") -Value ($winget + "`n") -Encoding utf8NoBOM

$iconUrl = if ($choco.PSObject.Properties['iconUrl']) { [string]$model.package.clients.chocolatey.iconUrl } else { '' }
$nuspecLines = @(
    '<?xml version="1.0" encoding="utf-8"?>',
    '<package xmlns="http://schemas.microsoft.com/packaging/2015/06/nuspec.xsd">',
    '  <metadata>',
    "    <id>$(Escape-Xml $chocoId)</id>",
    "    <version>$(Escape-Xml $version)</version>",
    "    <title>$(Escape-Xml ([string]$model.package.identity.name))</title>",
    "    <authors>$(Escape-Xml ([string]$model.package.identity.publisher))</authors>",
    "    <owners>$(Escape-Xml ([string]$model.package.identity.publisher))</owners>",
    "    <projectUrl>$(Escape-Xml ([string]$model.package.identity.homepage))</projectUrl>",
    "    <projectSourceUrl>$(Escape-Xml ([string]$model.package.release.sourceUrl))</projectSourceUrl>",
    "    <packageSourceUrl>$(Escape-Xml ([string]$model.package.clients.chocolatey.packageSourceUrl))</packageSourceUrl>",
    "    <licenseUrl>$(Escape-Xml ([string]$model.package.identity.licenseUrl))</licenseUrl>",
    $(if ($iconUrl) { "    <iconUrl>$(Escape-Xml $iconUrl)</iconUrl>" } else { $null }),
    "    <summary>$(Escape-Xml ([string]$model.package.identity.description))</summary>",
    "    <description>$(Escape-Xml ([string]$model.package.identity.description))</description>",
    "    <tags>$(Escape-Xml ([string]$model.package.clients.chocolatey.tags))</tags>",
    '  </metadata>',
    '  <files>',
    '    <file src="tools\**" target="tools" />',
    '  </files>',
    '</package>'
) | Where-Object { $null -ne $_ }
Set-Content -LiteralPath (Join-Path $OutputRoot "chocolatey/packages/$chocoId/$chocoId.nuspec") -Value (($nuspecLines -join "`n") + "`n") -Encoding utf8NoBOM

$installScript = @"
`$ErrorActionPreference = 'Stop'
`$packageArgs = @{
    packageName    = '$chocoId'
    fileType       = 'exe'
    url            = '$($model.package.artifacts.installer.url)'
    checksum       = '$($model.package.artifacts.installer.sha256)'
    checksumType   = 'sha256'
    silentArgs     = '$($model.package.artifacts.installer.silentArgs)'
    validExitCodes = @(0)
}
Install-ChocolateyPackage @packageArgs
"@
Set-Content -LiteralPath (Join-Path $OutputRoot "chocolatey/packages/$chocoId/tools/chocolateyInstall.ps1") -Value $installScript -Encoding utf8NoBOM

$name = Escape-Html ([string]$model.package.identity.name)
$description = Escape-Html ([string]$model.package.identity.description)
$displayVersion = Escape-Html $version
$sourceSha = Escape-Html ([string]$model.package.release.sourceSha)
$installerSha = Escape-Html ([string]$model.package.artifacts.installer.sha256)
$portableSha = Escape-Html ([string]$model.package.artifacts.portable.sha256)
$releaseUrl = Escape-Html ([string]$model.package.release.releaseUrl)
$publisher = Escape-Html ([string]$model.package.identity.publisher)
$license = Escape-Html ([string]$model.package.identity.license)
$interfaceHtml = ($interfaces | ForEach-Object {
    @"
<section aria-labelledby="client-$($_.client)">
<h3 id="client-$($_.client)">$(Escape-Html $_.label)</h3>
<p>$(Escape-Html $_.prerequisite)</p>
<pre><code>$(Escape-Html $_.installCommand)</code></pre>
<p>$(Escape-Html $_.limitation)</p>
</section>
"@
}) -join "`n"
$html = @"
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>$name $displayVersion - Windows Package Foundry</title>
<style>
body { font: 1rem/1.6 system-ui, sans-serif; margin: 0; color: #17202a; background: #fff; }
main { max-width: 52rem; margin: auto; padding: 1.5rem; }
a { color: #174b84; } a:focus-visible, summary:focus-visible { outline: 3px solid #174b84; outline-offset: 3px; }
.skip { position: absolute; left: 1rem; top: -5rem; } .skip:focus { top: 0; padding: .5rem; background: #fff; }
nav { display: flex; flex-wrap: wrap; gap: 1rem; }
section { margin-block: 1.5rem; } pre { white-space: pre-wrap; overflow-wrap: anywhere; background: #eef1f4; padding: .9rem; }
code { overflow-wrap: anywhere; } details { border: 1px solid #c1cbd2; padding: 1rem; margin-block: 1rem; } summary { cursor: pointer; font-weight: 600; }
dt { font-weight: 600; } dd { margin-inline-start: 0; margin-bottom: .5rem; }
</style>
</head>
<body>
<a class="skip" href="#main">Skip to package</a>
<main id="main">
<h1>$name <small>$displayVersion</small></h1>
<p>$description</p>
<p><strong>Approved distribution metadata</strong> — provenance, client lifecycle and promotion approved for this model.</p>
<p>Publisher: $publisher · License: $license</p>
<nav aria-label="Package information"><a href="#install">Install</a><a href="#trust">Trust and evidence</a><a href="#structured">Automation and agents</a></nav>
<section id="install" aria-labelledby="install-heading">
<h2 id="install-heading">Install</h2>
<p>Choose your package manager. Complete its prerequisite before running the native command.</p>
$interfaceHtml
</section>
<section id="trust" aria-labelledby="trust-heading">
<h2 id="trust-heading">Trust and evidence</h2>
<p><a href="$releaseUrl">Immutable product release</a>. Verify the release evidence and hashes before relying on it for high-assurance use.</p>
<details><summary>Show source identity and artifact checksums</summary>
<dl>
<dt>Provenance</dt><dd>approved</dd>
<dt>Lifecycle</dt><dd>approved</dd>
<dt>Promotion</dt><dd>approved</dd>
<dt>Source SHA</dt><dd><code>$sourceSha</code></dd>
<dt>Installer SHA-256</dt><dd><code>$installerSha</code></dd>
<dt>Portable SHA-256</dt><dd><code>$portableSha</code></dd>
</dl>
</details>
</section>
<section id="structured" aria-labelledby="structured-heading">
<h2 id="structured-heading">Automation and agents</h2>
<p>Use the generated versioned JSON catalog at <code>catalog/v1/catalog.json</code> in the projection root to discover package identity, state, client modes, prerequisites and commands. Follow its <code>detail</code> field for release and hash evidence. Do not scrape this page or infer remote-source support.</p>
<details><summary>Show machine-readable contract</summary>
<p>Catalog schema version 1; interface schema version 1. Read the selected client mode, prerequisite and limitation before using its install command. Missing or unsupported modes require a separate qualification; this page does not grant authority.</p>
</details>
</section>
</main>
</body>
</html>
"@
Set-Content -LiteralPath (Join-Path $OutputRoot "site/packages/$slug/index.html") -Value $html -Encoding utf8NoBOM

Write-Host "Generated public package projection for $($model.package.identity.id) $version."
