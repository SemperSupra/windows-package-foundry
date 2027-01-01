#requires -Version 5.1
# Disposable hosted CI only. Builds a local, synthetic two-program package.
param([ValidatePattern('^foundry-pair-fixture-[a-f0-9]{10}$')][string]$ReplayId,[ValidateSet('Quarantine','Interrupt','Recover')][string]$Mode='Quarantine')
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {throw 'Hosted CI only'}
$id='foundry-pair-fixture-'+[guid]::NewGuid().ToString('N').Substring(0,10)
if ($ReplayId) {$id=$ReplayId}
$root=Join-Path $env:RUNNER_TEMP $id
$feed=Join-Path $root feed
$lib=Join-Path $env:ChocolateyInstall "lib\$id\tools"
$marker=Join-Path $root 'preferences.txt'
$gate=Join-Path $root 'busy'
New-Item $feed -ItemType Directory -Force | Out-Null
if (!$ReplayId) {Set-Content $marker 'keep'}
$compiler=Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$expected=@{}
$packages=@{}
$ledger=Join-Path $root 'blocked.txt'
$context=Join-Path $root 'fixture.xml'
$journal=Join-Path $root 'pending.xml'
function Read-Blocked {
  $blocked=@{}
  foreach ($line in [IO.File]::ReadAllLines($ledger)) {
    if ($line -cnotmatch '^[A-F0-9]{64}$') {throw 'invalid quarantine'}
    $blocked[$line]=$true
  }
  return $blocked
}
function Block-Version([string]$Digest) {
  $bad=Read-Blocked
  $bad[$Digest]=$true
  $temp=Join-Path $root ([guid]::NewGuid().ToString('N'))
  [IO.File]::WriteAllLines($temp,[string[]]$bad.Keys)
  [IO.File]::Replace($temp,$ledger,(Join-Path $root 'previous.txt'))
}
function Invoke-LocalChoco([string[]]$Arguments) {
  & choco @Arguments
  if ($LASTEXITCODE -ne 0) {throw "choco failed $LASTEXITCODE"}
}
function New-TestPair([string]$Version) {
  $dir=Join-Path $root $Version
  $bin=Join-Path $dir tools
  New-Item $bin -ItemType Directory -Force | Out-Null
  foreach ($role in 'first','second') {
    $cs=Join-Path $dir "$role.cs"
    $exe=Join-Path $bin "$role.exe"
    Set-Content $cs @"
using System;
using System.IO;
using System.Threading;
class Fixture {
  static void Main(string[] a) {
    Console.WriteLine("$role-$Version");
    if (a.Length == 1 && a[0] == "--health") {
      if ("$role-$Version" == "second-1.2.0") Environment.Exit(7);
      return;
    }
    if (a.Length == 1) using (var file = File.Open(a[0], FileMode.Create, FileAccess.Write, FileShare.None)) {
      Thread.Sleep(6000);
    }
  }
}
"@
    & $compiler /nologo /target:exe "/out:$exe" $cs
    if ($LASTEXITCODE -ne 0) {throw 'compile'}
    $expected["$role-$Version"]=(Get-FileHash $exe).Hash
    New-Item "$exe.ignore" -ItemType File | Out-Null
  }
  $spec=Join-Path $dir "$id.nuspec"
  Set-Content $spec @"
<package><metadata><id>$id</id><version>$Version</version><authors>Fixture</authors>
<description>Temporary local pair for hosted lifecycle validation only.</description></metadata>
<files><file src="tools\**" target="tools" /></files></package>
"@
  Push-Location $dir
  try { Invoke-LocalChoco @('pack',$spec,"--output-directory=$feed",'--no-progress') } finally { Pop-Location }
  $packages[$Version]=(Get-FileHash (Join-Path $feed "$id.$Version.nupkg")).Hash
}
function Get-InstalledPair {
  $matchesFound=@(foreach($v in $packages.Keys) {
    if ((Get-FileHash (Join-Path $lib 'first.exe')).Hash -eq $expected["first-$v"] -and
        (Get-FileHash (Join-Path $lib 'second.exe')).Hash -eq $expected["second-$v"]) {$v}
  })
  if ($matchesFound.Count -ne 1) {throw 'unrecognized installed pair'}
  return $matchesFound[0]
}
function Assert-Pair([string]$Version) {
  if ((Get-InstalledPair) -ne $Version) {throw 'unexpected pair'}
  foreach ($role in 'first','second') {
    $file=Join-Path $lib "$role.exe"
    if ((Get-FileHash $file).Hash -ne $expected["$role-$Version"]) {throw 'digest mismatch'}
    if ((& $file) -ne "$role-$Version") {throw 'independent executable readback failed'}
  }
  if ((Get-Content $marker) -ne 'keep'){throw 'preferences changed'}
  Write-Host "PAIR PASS $Version"
}
function Invoke-IdleUpgrade {
  if (!(Test-Path $feed)) {Write-Host 'OFFLINE RETRY';return}
  try {$lock=[IO.File]::Open($gate,'OpenOrCreate','ReadWrite','None')}
  catch [IO.IOException] {Write-Host 'DEFERRED';return}
  try {
    if (Test-Path $journal) {
      $pending=Import-Clixml $journal
      if ($pending.previous -ne '1.3.0' -or $pending.current -ne '1.4.0') {throw 'unrecognized fixture journal'}
      if ((Get-InstalledPair) -ne $pending.current) {throw 'unexpected recovery pair'}
      $archive=Join-Path $pending.stage "$id.$($pending.previous).nupkg"
      if ((Get-FileHash $archive).Hash -ne $packages[$pending.previous]) {throw 'recovery digest'}
      Block-Version $packages[$pending.current]
      Invoke-LocalChoco @('upgrade',$id,"--version=$($pending.previous)",'--allow-downgrade','-y',"--source=$($pending.stage)",'--no-progress')
      Assert-Pair $pending.previous
      Remove-Item $journal
      Write-Host 'INTERRUPTED UPGRADE RECOVERED'
      return
    }
    $previous=Get-InstalledPair
    Assert-Pair $previous
    $current=$packages.Keys | Sort-Object {[version]$_} -Descending | Select-Object -First 1
    if ([version]$current -le [version]$previous) {Write-Host 'NO CHANGE';return}
    if ((Read-Blocked).ContainsKey($packages[$current])) {Write-Host 'QUARANTINED';$script:Skipped=$true;return}
    $stage=Join-Path $root ([guid]::NewGuid().ToString('N'))
    New-Item $stage -ItemType Directory | Out-Null
    foreach($v in @($current,$previous)){
      $name="$id.$v.nupkg"
      $src=Join-Path $feed $name
      if (!(Test-Path $src)) {Write-Host 'MISSING PACKAGE';return}
      Copy-Item $src $stage
      if ((Get-FileHash (Join-Path $stage $name)).Hash -ne $packages[$v]) {Write-Host 'PACKAGE REJECTED';return}
    }
    if ($Mode -eq 'Interrupt') {
      if ($previous -ne '1.3.0' -or $current -ne '1.4.0') {throw 'unexpected interruption fixture'}
      $temp=Join-Path $root 'pending.new'
      @{previous=$previous;current=$current;stage=$stage} | Export-Clixml $temp
      Move-Item $temp $journal
      Invoke-LocalChoco @('upgrade',$id,"--version=$current",'-y',"--source=$stage",'--no-progress')
      if ((Get-InstalledPair) -ne $current) {throw 'interrupt setup failed'}
      Write-Host 'EXIT BEFORE HEALTH CHECK'
      exit 93
    }
    try {
      Invoke-LocalChoco @('upgrade',$id,"--version=$current",'-y',"--source=$stage",'--no-progress')
      Assert-Pair $current
      foreach ($member in 'first','second') {
        & (Join-Path $lib "$member.exe") --health
        if ($LASTEXITCODE -ne 0) {throw 'fixture health'}
      }
    } catch {
      $reason=$_.Exception.Message
      $recorded=$true
      try {Block-Version $packages[$current]} catch {$recorded=$false}
      Invoke-LocalChoco @('upgrade',$id,"--version=$previous",'--allow-downgrade','-y',"--source=$stage",'--no-progress')
      Assert-Pair $previous
      if (!$recorded -or $reason -ne 'fixture health' -or $current -ne '1.2.0') {throw}
      Write-Host 'AUTOMATIC RECOVERY PASS'
    }
  } finally {$lock.Dispose()}
}
function Remove-TestPair {
  Invoke-LocalChoco @('uninstall',$id,'-y','--no-progress')
  if (Test-Path $lib){throw 'pair retained'}
}
if ($ReplayId) {
  $state=Import-Clixml $context
  $expected=$state.expected
  $packages=$state.packages
  if ($Mode -eq 'Interrupt') {
    Invoke-IdleUpgrade
    throw 'interruption not exercised'
  }
  if ($Mode -eq 'Recover') {
    Invoke-IdleUpgrade
    Assert-Pair '1.3.0'
    if (Test-Path $journal) {throw 'journal retained'}
    exit 0
  }
  $script:Skipped=$false
  Invoke-IdleUpgrade
  if (!$script:Skipped) {throw 'quarantine did not survive restart'}
  Assert-Pair '1.1.0'
  Write-Host "RESTART PASS pid=$PID"
  exit 0
}
[IO.File]::WriteAllText($ledger,'')
New-TestPair '1.0.0'
Invoke-LocalChoco @('install',$id,'-y',"--source=$feed",'--no-progress')
Assert-Pair '1.0.0'
New-TestPair '1.1.0'
foreach ($role in 'first','second') {
  if (Test-Path $gate){Remove-Item $gate}
  $busy=Start-Process -FilePath (Join-Path $lib "$role.exe") -ArgumentList ('"'+$gate+'"') -PassThru
  for($i=0;$i -lt 100 -and !(Test-Path $gate);$i++){Start-Sleep -Milliseconds 30}
  if (!(Test-Path $gate) -or $busy.HasExited){throw 'fixture not active'}
  Invoke-IdleUpgrade
  Assert-Pair '1.0.0'
  if ($busy.HasExited -or !$busy.WaitForExit(12000) -or $busy.ExitCode -ne 0){throw 'active process interrupted'}
}
Move-Item $feed "$feed-away"
Invoke-IdleUpgrade
Assert-Pair '1.0.0'
Move-Item "$feed-away" $feed
$archive=Join-Path $feed "$id.1.1.0.nupkg"
Move-Item $archive "$archive-away"
Invoke-IdleUpgrade
Assert-Pair '1.0.0'
Set-Content $archive 'synthetic wrong content'
Invoke-IdleUpgrade
Assert-Pair '1.0.0'
Move-Item "$archive-away" $archive -Force
Invoke-IdleUpgrade
Assert-Pair '1.1.0'
Invoke-IdleUpgrade
Assert-Pair '1.1.0'
# Explicit recovery to the previously checked release.
Invoke-LocalChoco @('upgrade',$id,'--version=1.0.0','--allow-downgrade','-y',"--source=$feed",'--no-progress')
Assert-Pair '1.0.0'
Remove-TestPair
Invoke-LocalChoco @('install',$id,'-y',"--source=$feed",'--no-progress')
Assert-Pair '1.1.0'
New-TestPair '1.2.0'
Invoke-IdleUpgrade
Assert-Pair '1.1.0'
if ((Read-Blocked).Count -ne 1) {throw 'failed health check was not recorded'}
Invoke-IdleUpgrade
Assert-Pair '1.1.0'
@{packages=$packages;expected=$expected} | Export-Clixml $context
& powershell.exe -NoProfile -NonInteractive -File $PSCommandPath -ReplayId $id
if ($LASTEXITCODE -ne 0) {throw 'process restart test failed'}
$backup=[IO.File]::ReadAllText($ledger)
try {
  [IO.File]::WriteAllText($ledger,'incomplete')
  try {Invoke-IdleUpgrade;throw 'accepted malformed history'} catch {
    if ($_.Exception.Message -ne 'invalid quarantine') {throw}
  }
  Assert-Pair '1.1.0'
  Write-Host 'DAMAGED HISTORY REFUSED'
} finally {[IO.File]::WriteAllText($ledger,$backup)}
New-TestPair '1.3.0'
Invoke-IdleUpgrade
Assert-Pair '1.3.0'
New-TestPair '1.4.0'
@{packages=$packages;expected=$expected} | Export-Clixml $context
& powershell.exe -NoProfile -NonInteractive -File $PSCommandPath -ReplayId $id -Mode Interrupt
if ($LASTEXITCODE -ne 93 -or !(Test-Path $journal)) {throw 'interruption failed'}
if ((Get-InstalledPair) -ne '1.4.0') {throw 'interruption not after install'}
& powershell.exe -NoProfile -NonInteractive -File $PSCommandPath -ReplayId $id -Mode Recover
if ($LASTEXITCODE -ne 0) {throw 'recovery failed'}
Assert-Pair '1.3.0'
Invoke-IdleUpgrade
Assert-Pair '1.3.0'
New-TestPair '1.5.0'
Invoke-IdleUpgrade
Assert-Pair '1.5.0'
Remove-TestPair
Write-Host 'PAIRED LIFECYCLE PASS'

# Retain only the exact disposable synthetic inputs that the lifecycle tested.
# This directory is never a distribution/feed, never holds a real product, and
# is materialized only after the parent run has completed every check and cleanup.
$proof = Join-Path $env:RUNNER_TEMP 'foundry-paired-fixture-test-only'
if (Test-Path -LiteralPath $proof) { throw 'Fixture evidence path already exists' }
if ($env:PAIR_FIXTURE_RUNNER -cnotin @('windows-2022','windows-2025') -or
    $env:FIXTURE_HEAD_SHA -cnotmatch '^[a-f0-9]{40}$' -or
    $env:GITHUB_RUN_ID -cnotmatch '^[0-9]+$') { throw 'Expected hosted fixture identity' }
$checkout = (git rev-parse HEAD)
if ($LASTEXITCODE -ne 0 -or $checkout -cnotmatch '^[a-f0-9]{40}$') { throw 'Checkout identity missing' }
$versions = @('1.0.0','1.1.0','1.2.0','1.3.0','1.4.0','1.5.0')
if ($packages.Count -ne $versions.Count -or $expected.Count -ne (2*$versions.Count)) { throw 'Fixture subject count' }
New-Item -ItemType Directory -Path $proof | Out-Null
$subjects = @()
foreach ($v in $versions) {
    $filename = "$id.$v.nupkg"
    $from = Join-Path $feed $filename
    $digest = (Get-FileHash -LiteralPath $from -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($digest -cne $packages[$v].ToLowerInvariant()) { throw 'Tested package bytes changed' }
    Copy-Item -LiteralPath $from -Destination (Join-Path $proof $filename)
    if ((Get-FileHash -LiteralPath (Join-Path $proof $filename) -Algorithm SHA256).Hash.ToLowerInvariant() -cne $digest) { throw 'Retained package bytes changed' }
    $subjects += [ordered]@{
        version = $v
        file = $filename
        sha256 = $digest
        binaries = [ordered]@{
            'first.exe' = $expected["first-$v"].ToLowerInvariant()
            'second.exe' = $expected["second-$v"].ToLowerInvariant()
        }
    }
}
$receipt = [ordered]@{
    schemaVersion = 1
    scope = 'synthetic-local-chocolatey-fixture-test-only'
    packageId = $id
    headSha = $env:FIXTURE_HEAD_SHA
    checkoutSha = $checkout
    runId = $env:GITHUB_RUN_ID
    runner = $env:PAIR_FIXTURE_RUNNER
    scriptSha256 = (Get-FileHash -LiteralPath $PSCommandPath -Algorithm SHA256).Hash.ToLowerInvariant()
    packages = $subjects
    checks = [ordered]@{
        initialInstall = 'passed'
        busyDeferralBothMembers = 'passed'
        offlineMissingCorruptRefusal = 'passed'
        repeatUpgrade = 'passed'
        explicitDowngrade = 'passed'
        healthFailureRollback = 'passed'
        restartPersistentQuarantine = 'passed'
        damagedHistoryRefusal = 'passed'
        interruptionAfterCompleteInstallRecovery = 'passed'
        laterUpgrade = 'passed'
        uninstallCleanup = 'passed'
    }
    verdict = 'synthetic-lifecycle-passed-not-promotion'
}
$receipt | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $proof 'fixture-receipt.json') -Encoding UTF8
Set-Content -LiteralPath (Join-Path $proof 'TEST-FIXTURE-ONLY.txt') -Encoding UTF8 -Value 'SYNTHETIC TEST ONLY. Never install outside disposable qualification, publish as a release, or add packages to any feed. Not real product evidence or promotion authority.'
Write-Host 'PAIRED FIXTURE RECEIPT COMPLETE'
