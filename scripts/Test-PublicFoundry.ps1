#Requires -Version 7.0
[CmdletBinding()]
param(
    [string] $RepositoryRoot = (Resolve-Path '.').Path
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$required = @(
    'README.md',
    'AGENTS.md',
    '.github/copilot-instructions.md',
    'actions/release-trust/action.yml',
    'actions/release-trust/scripts/New-FoundryTrustBundle.ps1',
    'actions/release-trust/scripts/Complete-FoundryTrustBundle.ps1',
    'scripts/Test-PublicFoundry.ps1',
    'scripts/Test-ReleaseTrustBundle.ps1',
    'scripts/New-PublicPackageProjection.ps1',
    'scripts/Test-WinGetClientLifecycle.ps1',
    'scripts/Test-WinGetPortableLifecycle.ps1',
    '.github/workflows/release-trust-selftest.yml',
    '.github/workflows/winspect-mvp-client-lifecycle.yml',
    '.foundry/repository-role.json',
    'tests/fixtures/public-package.json',
    'docs/usage.md',
    'docs/client-interface-contract.md',
    'docs/client-interface-redteam.md',
    'docs/trust-model.md',
    'docs/release-trust.md'
)

foreach ($relative in $required) {
    $path = Join-Path $RepositoryRoot $relative
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Missing required public Foundry artifact: $relative"
    }
}

$usageText = Get-Content -LiteralPath (Join-Path $RepositoryRoot 'docs/usage.md') -Raw
foreach ($requiredUsageToken in @(
    '## Humans',
    '## Product automation',
    '## Agents',
    'Client UX and DX contract',
    'docs/client-interface-contract.md',
    'External registry policy',
    'optional downstream mirrors',
    'must not become a release dependency',
    'gh attestation verify',
    '.foundry/repository-role.json'
)) {
    if (-not $usageText.Contains($requiredUsageToken, [StringComparison]::Ordinal)) {
        throw "Public usage contract lost required marker: $requiredUsageToken"
    }
}

$clientText = Get-Content -LiteralPath (Join-Path $RepositoryRoot 'docs/client-interface-contract.md') -Raw
foreach ($requiredClientToken in @(
    '## Primary UX requirement',
    'package manager''s native commands',
    '## Human interface',
    '## Automation interface',
    '## Agent interface',
    '## GitHub Pages role',
    'static hosting',
    '## Protocol adapter requirement',
    '### Scoop',
    '### WinGet',
    '### Chocolatey',
    'one generated public package model',
    'thin stateless protocol adapters'
)) {
    if (-not $clientText.Contains($requiredClientToken, [StringComparison]::Ordinal)) {
        throw "Public client interface contract lost required marker: $requiredClientToken"
    }
}

$redTeamText = Get-Content -LiteralPath (Join-Path $RepositoryRoot 'docs/client-interface-redteam.md') -Raw
foreach ($requiredRedTeamToken in @(
    'Prefer static generation over a framework SPA',
    'Reject the static-NuGet-v3 shortcut',
    'Generate atomically',
    'Fail closed on lifecycle/promotion state',
    'WinGet REST source adapter',
    'Chocolatey/NuGet HTTP feed adapter'
)) {
    if (-not $redTeamText.Contains($requiredRedTeamToken, [StringComparison]::Ordinal)) {
        throw "Client-interface red-team record lost required marker: $requiredRedTeamToken"
    }
}

$agentsText = Get-Content -LiteralPath (Join-Path $RepositoryRoot 'AGENTS.md') -Raw
foreach ($requiredAgentToken in @('docs/usage.md', 'docs/client-interface-contract.md', 'native package-manager consumption')) {
    if (-not $agentsText.Contains($requiredAgentToken, [StringComparison]::Ordinal)) {
        throw "AGENTS.md lost required client-interface marker: $requiredAgentToken"
    }
}

$copilotText = Get-Content -LiteralPath (Join-Path $RepositoryRoot '.github/copilot-instructions.md') -Raw
foreach ($requiredCopilotToken in @('docs/client-interface-contract.md', 'native package-manager consumption', 'GitHub Pages SPA')) {
    if (-not $copilotText.Contains($requiredCopilotToken, [StringComparison]::Ordinal)) {
        throw "Copilot instructions lost required client-interface marker: $requiredCopilotToken"
    }
}

$scanPaths = @(
    Join-Path $RepositoryRoot 'actions',
    Join-Path $RepositoryRoot '.github/workflows'
)

$usesPattern = '(?m)^\s*-?\s*uses:\s*([^\s#]+)'
foreach ($root in $scanPaths) {
    foreach ($file in @(Get-ChildItem -LiteralPath $root -Recurse -File -Include *.yml,*.yaml -ErrorAction Stop)) {
        $text = Get-Content -LiteralPath $file.FullName -Raw
        foreach ($match in [regex]::Matches($text, $usesPattern)) {
            $reference = $match.Groups[1].Value.Trim('"', "'")
            if ($reference.StartsWith('./', [StringComparison]::Ordinal) -or $reference.StartsWith('docker://', [StringComparison]::OrdinalIgnoreCase)) {
                continue
            }
            if ($reference -notmatch '@[0-9a-fA-F]{40}$') {
                throw "External action is not pinned by full commit SHA in $($file.FullName): $reference"
            }
        }
    }
}

$actionText = Get-Content -LiteralPath (Join-Path $RepositoryRoot 'actions/release-trust/action.yml') -Raw
foreach ($requiredToken in @(
    'foundry-checksums.sha256',
    'foundry-sbom.spdx.json',
    'foundry-build-context.json',
    'foundry-trust-manifest.json',
    'actions/attest@',
    'anchore/sbom-action@',
    'actions/upload-artifact@'
)) {
    if (-not $actionText.Contains($requiredToken, [StringComparison]::Ordinal)) {
        throw "Release trust action lost required capability marker: $requiredToken"
    }
}

if ($actionText -match '[a-z0-9_.-]+-private\b') { throw 'Private repository marker in action.' }
$forbidden = @(
    'WINGET_GITHUB_TOKEN',
    'CHOCO_API_KEY',
    'SCOOP_GITHUB_TOKEN',
    'pull_request_target'
)
foreach ($token in $forbidden) {
    if ($actionText.Contains($token, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Release trust action contains forbidden private/promotion capability marker: $token"
    }
}

# Prove one approved public model generates all client/human surfaces and that
# promotion drift fails closed.
$fixture = Join-Path $RepositoryRoot 'tests/fixtures/public-package.json'
$generator = Join-Path $RepositoryRoot 'scripts/New-PublicPackageProjection.ps1'
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('foundry-public-projection-' + [guid]::NewGuid().ToString('N'))
try {
    & $generator -InputPath $fixture -OutputRoot $tempRoot

    foreach ($relative in @(
        'catalog/v1/catalog.json',
        'catalog/v1/packages/fixture-app.json',
        'bucket/fixture-app.json',
        'distribution/winget/Example.FixtureApp/1.2.3/Example.FixtureApp.yaml',
        'chocolatey/packages/fixture-app/fixture-app.nuspec',
        'chocolatey/packages/fixture-app/tools/chocolateyInstall.ps1',
        'site/packages/fixture-app/index.html'
    )) {
        if (-not (Test-Path -LiteralPath (Join-Path $tempRoot $relative) -PathType Leaf)) {
            throw "Projection generator did not create required output: $relative"
        }
    }

    $scoop = Get-Content -LiteralPath (Join-Path $tempRoot 'bucket/fixture-app.json') -Raw | ConvertFrom-Json
    if ($scoop.version -ne '1.2.3' -or $scoop.architecture.'64bit'.hash -ne ('b' * 64)) {
        throw 'Generated Scoop fixture lost version/hash binding.'
    }
    if (@($scoop.bin) -notcontains 'App/Fixture/fixture.exe') {
        throw 'Generated Scoop fixture lost portable archive-relative binary path.'
    }

    $wingetText = Get-Content -LiteralPath (Join-Path $tempRoot 'distribution/winget/Example.FixtureApp/1.2.3/Example.FixtureApp.yaml') -Raw
    foreach ($token in @(
        '# yaml-language-server: $schema=https://aka.ms/winget-manifest.singleton.1.10.0.schema.json',
        'Example.FixtureApp',
        "InstallerType: 'zip'",
        "NestedInstallerType: 'portable'",
        "RelativeFilePath: 'App\Fixture\fixture.exe'",
        "PortableCommandAlias: 'fixture'",
        ('b' * 64),
        'ManifestVersion: 1.10.0'
    )) {
        if (-not $wingetText.Contains($token, [StringComparison]::Ordinal)) {
            throw "Generated WinGet fixture lost required token: $token"
        }
    }
    if ($wingetText.Contains("Scope: 'user'", [StringComparison]::Ordinal)) {
        throw 'Portable WinGet projection contains unsupported Scope metadata.'
    }
    if ($wingetText.Contains(('a' * 64), [StringComparison]::Ordinal)) {
        throw 'Portable WinGet projection unexpectedly uses the NSIS installer hash.'
    }

    # Progressive disclosure from the same generated facts, independent of
    # native installer execution. The fixture is synthetic; this is not promotion.
    $catalog = Get-Content -LiteralPath (Join-Path $tempRoot 'catalog/v1/catalog.json') -Raw | ConvertFrom-Json
    $entry = @($catalog.packages)[0]
    if ($catalog.interfaceSchemaVersion -ne 1 -or $entry.detail -ne 'packages/fixture-app.json' -or @($entry.interfaces).Count -ne 3) {
        throw 'Machine-readable discovery contract missing or malformed.'
    }
    $expectedModes = @{ scoop = 'git-bucket'; winget = 'local-manifest'; chocolatey = 'local-folder' }
    $html = Get-Content -LiteralPath (Join-Path $tempRoot 'site/packages/fixture-app/index.html') -Raw
    foreach ($client in @($entry.interfaces)) {
        if ($client.mode -ne $expectedModes[$client.client] -or -not $client.prerequisite -or -not $client.limitation -or -not $client.installCommand) {
            throw 'Client interface lacks mode, prerequisite, limitation or command.'
        }
        foreach ($value in @($client.prerequisite, $client.limitation, $client.installCommand)) {
            if (-not $html.Contains([System.Net.WebUtility]::HtmlEncode([string]$value), [StringComparison]::Ordinal)) {
                throw 'Human and machine interface semantics drifted.'
            }
        }
    }
    foreach ($markup in @('lang="en"', 'href="#main"', '<main id="main">', '<h1>', '<h2 id="install-heading">', '<details><summary>', 'catalog/v1/catalog.json', 'Approved distribution metadata', 'not a WinGet REST source', 'no remote HTTP feed is implied')) {
        if (-not $html.Contains($markup, [StringComparison]::Ordinal)) { throw "Human progressive disclosure lost required marker: $markup" }
    }
    if ($html -match '(?i)<script[ >]') { throw 'Critical client instructions must not require JavaScript.' }
    $detail = Get-Content -LiteralPath (Join-Path $tempRoot 'catalog/v1/packages/fixture-app.json') -Raw | ConvertFrom-Json
    if ($detail.package.release.version -ne $entry.version -or $detail.package.state.promotion -ne $entry.state.promotion) {
        throw 'Catalog/detail candidate binding drifted.'
    }
    foreach ($case in @('traversal', 'terminal-lf', 'trailing-dot', 'reserved-device', 'different-release', 'different-artifact', 'extra', 'nested', 'url', 'list', 'scalar')) {
        $badPath = Join-Path $tempRoot "unsafe-$case.json"
        $bad = Get-Content -LiteralPath $fixture -Raw | ConvertFrom-Json
        $expectedError = 'Unsafe package identity'
        switch ($case) {
            'extra' { $bad | Add-Member NoteProperty extra 'canary'; $expectedError = 'Unexpected public model field' }
            'nested' { $bad.package.clients.winget.nestedInstallerFiles[0] | Add-Member NoteProperty extra 'canary'; $expectedError = 'Unexpected public model field' }
            'url' { $bad.package.identity.homepage += '?test=1'; $expectedError = 'Unexpected public origin' }
            'list' { $bad.package.clients.scoop.bin = @(@{extra='canary'}); $expectedError = 'Unexpected public model list' }
            'scalar' { $bad.package.identity.name = @{extra='canary'}; $expectedError = 'Unexpected public model scalar' }
            'traversal' { $bad.package.slug = '../escape' }
            'terminal-lf' { $bad.package.slug = "fixture`n" }
            'trailing-dot' { $bad.package.clients.chocolatey.id = 'fixture.' }
            'reserved-device' { $bad.package.clients.scoop.id = 'NUL.exe' }
            'different-release' {
                $bad.package.release.releaseUrl = 'https://github.com/example/project/releases/tag/v9.9.9'
                $expectedError = 'Release URL does not match'
            }
            'different-artifact' {
                $bad.package.artifacts.portable.url = 'https://github.com/example/other/releases/download/v1.2.3/FixturePortable-v1.2.3.zip'
                $expectedError = 'Artifact URL does not match'
            }
        }
        $bad | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $badPath -Encoding utf8NoBOM
        $output = Join-Path $tempRoot "unsafe-output-$case"
        $rejectedUnsafe = $false
        try { & $generator -InputPath $badPath -OutputRoot $output } catch {
            if ($_.Exception.Message -match $expectedError) { $rejectedUnsafe = $true } else { throw }
        }
        if (-not $rejectedUnsafe -or (Test-Path -LiteralPath $output)) { throw "Unsafe input $case did not fail before emission." }
    }

    # Each client error must be rejected before the catalog or site exists.
    $clientCases = @(
        @{ name='empty-bin'; edit={ $clients.scoop.bin = @() }; error='Scoop projection requires' }
        @{ name='empty-nested'; edit={ $clients.winget.nestedInstallerFiles = @() }; error='Portable WinGet projection requires' }
        @{ name='blank-bin'; edit={ $clients.scoop.bin = @('') }; error='archive path' }
        @{ name='rooted'; edit={ $clients.scoop.bin += 'C:\fixture.exe' }; error='archive path' }
        @{ name='parent'; edit={ $clients.scoop.bin[0] = 'App/..\fixture.exe' }; error='archive path' }
        @{ name='device'; edit={ $clients.scoop.bin[0] = 'App/NUL.exe' }; error='archive path' }
        @{ name='empty-segment'; edit={ $files[1].relativeFilePath = 'App//fixture.exe' }; error='archive path' }
        @{ name='padded'; edit={ $files[1].relativeFilePath = 'App /fixture.exe' }; error='archive path' }
        @{ name='network'; edit={ $files[0].relativeFilePath = '\\example.invalid\fixture.exe' }; error='archive path' }
        @{ name='blank-path'; edit={ $files[0].relativeFilePath = '' }; error='archive path' }
        @{ name='cmd'; edit={ $files[0].relativeFilePath = 'run.CMD' }; error='CMD launcher' }
        @{ name='alias'; edit={ $files[0].portableCommandAlias = 'bad/name' }; error='WinGet alias' }
        @{ name='device-alias'; edit={ $files[0].portableCommandAlias = 'COM1' }; error='WinGet alias' }
        @{ name='repeat-alias'; edit={ $files[1].portableCommandAlias = 'FIXTURE' }; error='Duplicate WinGet alias' }
        @{ name='manifest-version'; edit={ $clients.winget.manifestVersion = '1.x.0' }; error='manifest version' }
        @{ name='installer-token'; edit={ $bad.package.artifacts.installer.scope = 'invalid value' }; error='metadata token' }
        @{ name='unused-path'; edit={ $clients.winget.artifact = 'installer'; $files[0].relativeFilePath = '../fixture.exe' }; error='archive path' }
    )
    foreach ($test in $clientCases) {
        $bad = Get-Content -LiteralPath $fixture -Raw | ConvertFrom-Json
        $clients = $bad.package.clients
        $files = $clients.winget.nestedInstallerFiles
        & $test.edit
        $badPath = Join-Path $tempRoot "unsafe-$($test.name).json"
        $output = Join-Path $tempRoot "unsafe-output-$($test.name)"
        $bad | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $badPath -Encoding utf8NoBOM
        $rejected = $false
        try { & $generator -InputPath $badPath -OutputRoot $output } catch {
            if ($_.Exception.Message -notmatch $test.error) { throw }
            $rejected = $true
        }
        if (!$rejected -or (Test-Path -LiteralPath $output)) {
            throw "Client input $($test.name) did not fail before emission."
        }
    }

    # An installer-mode manifest needs no nested portable entries.
    $direct = Get-Content -LiteralPath $fixture -Raw | ConvertFrom-Json
    $direct.package.clients.winget.artifact = 'installer'
    $direct.package.clients.winget.nestedInstallerFiles = @()
    $direct.package.clients.scoop.bin = @('Fixture App/Prüfung/ตัวอย่าง.exe')
    $directPath = Join-Path $tempRoot 'direct.json'
    $directRoot = Join-Path $tempRoot 'direct'
    $direct | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $directPath -Encoding utf8NoBOM
    & $generator -InputPath $directPath -OutputRoot $directRoot
    $directYaml = Get-Content -LiteralPath (Join-Path $directRoot 'distribution/winget/Example.FixtureApp/1.2.3/Example.FixtureApp.yaml') -Raw
    if (!$directYaml.Contains(('a' * 64)) -or $directYaml.Contains('NestedInstallerFiles:')) {
        throw 'Installer-mode manifest lost its direct installer binding.'
    }

    $pendingPath = Join-Path $tempRoot 'pending.json'
    $pending = Get-Content -LiteralPath $fixture -Raw | ConvertFrom-Json
    $pending.package.state.promotion = 'pending-client-lifecycle-proof'
    $pending | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $pendingPath -Encoding utf8NoBOM
    $rejected = $false
    try {
        & $generator -InputPath $pendingPath -OutputRoot (Join-Path $tempRoot 'should-not-exist')
    } catch {
        if ($_.Exception.Message -match 'Installable projection denied') {
            $rejected = $true
        } else {
            throw
        }
    }
    if (-not $rejected) {
        throw 'Projection generator accepted a package without lifecycle/promotion approval.'
    }
} finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force
    }
}

Write-Host 'Public Foundry structure, usage/client contracts, projection generation, and immutable action-pin validation passed.'
