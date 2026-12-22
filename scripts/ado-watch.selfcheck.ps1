<#
.SYNOPSIS
  Offline self-check of ado-watch.ps1's multi-organization handling.

.DESCRIPTION
  Runs the watcher against a mocked Azure DevOps (Invoke-RestMethod is replaced; nothing goes over the
  network) with USERPROFILE pointed at a throw-away temp folder and a fake az.cmd, so the real data folder
  is never touched. Prints PASS/FAIL per check and exits 1 on any failure.
  Run: powershell -NoProfile -ExecutionPolicy Bypass -File scriptsdo-watch.selfcheck.ps1
#>
$ErrorActionPreference = 'Stop'
$Script = Join-Path $PSScriptRoot 'ado-watch.ps1'
$Root = Join-Path ([IO.Path]::GetTempPath()) ("todo-pane-selfcheck-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force $Root | Out-Null
Set-Content -Path (Join-Path $Root 'az.cmd') -Value '@echo faketoken' -Encoding Ascii
$env:USERPROFILE = Join-Path $Root 'home'
$data = Join-Path $env:USERPROFILE '.claude\todo-pane'
$global:Ids = @{}; $global:Fail = @{}
function global:Invoke-RestMethod {
    param($Uri, $Method, $Headers, $Body, $ContentType)
    if ($Uri -notmatch '^https://dev\.azure\.com/([^/]+)/') { throw "unexpected url $Uri" }
    $org = $Matches[1].ToLower()
    if ($Method -and $Method -ne 'Get' -and $Uri -notmatch '/_apis/wit/wiql') { throw "write attempted: $Method $Uri" }
    if ($global:Fail[$org]) { throw "401 Unauthorized ($org)" }
    if ($Uri -match 'connectionData') { return [pscustomobject]@{ authenticatedUser = [pscustomobject]@{ id = 'me'; providerDisplayName = 'Me' } } }
    if ($Uri -match '/_apis/wit/wiql') { return [pscustomobject]@{ workItems = @($global:Ids[$org] | ForEach-Object { [pscustomobject]@{ id = $_ } }) } }
    if ($Uri -match 'workitems\?ids=([0-9,]+)') {
        return [pscustomobject]@{ value = @($Matches[1] -split ',' | ForEach-Object { [pscustomobject]@{ id = [int]$_; fields = [pscustomobject]@{ 'System.WorkItemType' = 'Bug'; 'System.Title' = "t$_"; 'System.TeamProject' = 'P' } } }) }
    }
    if ($Uri -match '/_apis/projects\?') { if ($org -eq 'prim') { return [pscustomobject]@{ value = @([pscustomobject]@{ name = 'P' }) } } return [pscustomobject]@{ value = @() } }
    throw "unmocked $Uri"
}
function Write-Settings($orgs) {
    $s = [ordered]@{ organization = 'Prim'; az = (Join-Path $Root 'az.cmd'); quietHours = '00:00-23:59'
        events = @{ tester = $false; childItems = $false; mention = $false; prReplies = $false; failedBuild = $false; mergeConflict = $false; reviewer = $false } }
    if ($orgs) { $s.organizations = $orgs }
    $s | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $data 'alerts.json') -Encoding UTF8
}
function Run { & $Script *> $null; [pscustomobject]@{ inbox = (Get-Content "$data\inbox.json" -Raw | ConvertFrom-Json); state = (Get-Content "$data\watch-state.json" -Raw | ConvertFrom-Json) } }
$fails = 0
function Check([string]$Name, [bool]$Ok) { if ($Ok) { "PASS $Name" } else { "FAIL $Name"; $script:fails++ } }
function Keys($r) { @($r.inbox.items | ForEach-Object { $_.key } | Sort-Object) -join ',' }

New-Item -ItemType Directory -Force $data | Out-Null
# single organization: original keys and state shape
Write-Settings $null; $global:Ids = @{ prim = @(100) }
$r = Run
Check 'single: key unprefixed' ((Keys $r) -eq 'wi-assigned:100')
Check 'single: state shape unchanged' ((@($r.state.PSObject.Properties.Name) -join ',') -eq 'seen,baseline,updated,emptySince')
Check 'single: complete' ($r.inbox.complete -eq $true)
# add a second organization (also listed twice, other case) with the same id: baseline, no flood
Write-Settings @('Contoso', ' contoso ', 'PRIM'); $global:Ids = @{ prim = @(100); contoso = @(100) }
$r = Run
Check 'multi: both keys' ((Keys $r) -eq 'wi-assigned:100,wi-assigned:contoso:100')
$c = $r.inbox.items | Where-Object { $_.key -eq 'wi-assigned:contoso:100' }
Check 'multi: title prefix' ($c.title -eq '[Contoso] Bug 100: t100')
Check 'multi: new org is baseline' ($c.baseline -eq $true)
Check 'multi: url uses org' ($c.url -eq 'https://dev.azure.com/Contoso/P/_workitems/edit/100')
Check 'multi: state block per org' ($null -ne $r.state.orgs.contoso.seen -and $null -ne $r.state.seen)
# a new item in the extra org is not baseline
$global:Ids = @{ prim = @(100); contoso = @(100, 200) }
$r = Run
$n = $r.inbox.items | Where-Object { $_.key -eq 'wi-assigned:contoso:200' }
Check 'multi: new item not baseline' ($n -and $n.baseline -eq $false)
# extra org fails wholly: its items carried forward, complete stays true, its state untouched
$prevBlock = ($r.state.orgs.contoso | ConvertTo-Json -Compress)
$global:Fail = @{ contoso = $true }; $global:Ids = @{ prim = @(100) }
$r = Run
Check 'fail: items carried' ((Keys $r) -eq 'wi-assigned:100,wi-assigned:contoso:100,wi-assigned:contoso:200')
Check 'fail: complete true' ($r.inbox.complete -eq $true)
Check 'fail: state block untouched' (($r.state.orgs.contoso | ConvertTo-Json -Compress) -eq $prevBlock)
Check 'fail: error recorded' (@($r.inbox.errors | Where-Object { $_ -like '`[Contoso`] organization:*' }).Count -eq 1)
# primary fails wholly in multi mode: other org still read, complete false
$global:Fail = @{ prim = $true }; $global:Ids = @{ contoso = @(100, 200) }
$r = Run
Check 'primary fail: other org read, primary carried' ((Keys $r) -eq 'wi-assigned:100,wi-assigned:contoso:100,wi-assigned:contoso:200')
Check 'primary fail: complete false' ($r.inbox.complete -eq $false)
# projects list that the extra org does not have: skipped, carried, no error, complete true
$global:Fail = @{}; $global:Ids = @{ prim = @(100); contoso = @() }
$a = Get-Content (Join-Path $data 'alerts.json') -Raw | ConvertFrom-Json; $a | Add-Member projects @('P'); $a | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $data 'alerts.json') -Encoding UTF8
$r = Run
Check 'skip: carried' ((Keys $r) -eq 'wi-assigned:100,wi-assigned:contoso:100,wi-assigned:contoso:200')
Check 'skip: no error, complete' ($r.inbox.complete -eq $true -and @($r.inbox.errors).Count -eq 0)
"failures: $fails"
Remove-Item $Root -Recurse -Force -ErrorAction SilentlyContinue
if ($fails -gt 0) { exit 1 }
