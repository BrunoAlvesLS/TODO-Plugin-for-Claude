<#
.SYNOPSIS
  Shows the current alerts.json as the plugin's Settings-tab options, so the tab can be pre-filled.

.DESCRIPTION
  The TODO pane cannot fill its own Settings tab. This script reads alerts.json and prints the
  "options" block for pluginConfigs["todo-pane@inline"] in Claude's settings.json, using the field
  names from plugin.json userConfig: numbers as numbers, alerts as true/false, lists as comma text.
  By default it only prints; nothing is written.

  Requires PowerShell 7 (pwsh).

.PARAMETER AlertsPath
  alerts.json to read. Default: %USERPROFILE%\.claude\todo-pane\alerts.json

.PARAMETER SettingsPath
  A Claude settings.json. Read only, to keep an existing playbookPath; with -Write, the file to update.

.PARAMETER Write
  Merge the options into -SettingsPath (pluginConfigs["todo-pane@inline"].options), keeping every
  other key. The file is first copied to <file>.bak.

.EXAMPLE
  pwsh -File prefill-settings-options.ps1 -SettingsPath "$env:USERPROFILE\.claude\settings.json"
#>
param(
    [string]$AlertsPath = (Join-Path $env:USERPROFILE '.claude\todo-pane\alerts.json'),
    [string]$SettingsPath = '',
    [switch]$Write,
    [string]$PluginKey = 'todo-pane@inline'
)

$ErrorActionPreference = 'Stop'
$pluginKey = $PluginKey

function Read-JsonFile([string]$path) {
    $text = Get-Content -LiteralPath $path -Raw -Encoding utf8
    if ([string]::IsNullOrWhiteSpace($text)) { return [ordered]@{} }
    return $text | ConvertFrom-Json -AsHashtable
}

function Test-Filled($value) {
    return ($null -ne $value) -and -not (($value -is [string]) -and [string]::IsNullOrWhiteSpace($value))
}

function Join-List($value) {
    return (@($value) | ForEach-Object { "$_".Trim() } | Where-Object { $_ }) -join ', '
}

if (-not (Test-Path -LiteralPath $AlertsPath)) { throw "alerts.json not found: $AlertsPath" }
if ($Write -and -not $SettingsPath) { throw '-Write needs -SettingsPath.' }

$alerts = Read-JsonFile $AlertsPath
$options = [ordered]@{}

$settings = $null
if ($SettingsPath -and (Test-Path -LiteralPath $SettingsPath)) {
    $settings = Read-JsonFile $SettingsPath
    foreach ($key in @($pluginKey, 'todo-pane')) {
        $old = $settings['pluginConfigs']?[$key]?['options']
        if ($old -and (Test-Filled $old['playbookPath']) -and -not $options.Contains('playbookPath')) {
            $options['playbookPath'] = [string]$old['playbookPath']
        }
    }
}

# Numbers; the fallbacks are the pane's own defaults when alerts.json has no value.
$numbers = [ordered]@{ intervalMinutes = 10; windowDays = 30; keepResolvedDays = $null; newTaskHours = $null }
foreach ($name in $numbers.Keys) {
    $value = $alerts[$name]
    $n = 0.0
    if ((Test-Filled $value) -and [double]::TryParse("$value", [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n)) {
        $options[$name] = [int][math]::Floor($n)
    } elseif ($null -ne $numbers[$name]) {
        $options[$name] = [int]$numbers[$name]
    }
}

$repository = "$($alerts['repository'])".Trim()
if ($repository) { $options['repository'] = $repository }

$projects = if ($alerts.Contains('projects')) { Join-List $alerts['projects'] } else { '' }
$options['projects'] = if ($projects) { $projects } else { 'all' }

$quiet = "$($alerts['quietHours'])".Trim()
$options['quietHours'] = if ($quiet) { $quiet } else { 'none' }

$exclude = if ($alerts.Contains('excludeTypes')) { Join-List $alerts['excludeTypes'] } else { '' }
$options['excludeTypes'] = if ($exclude) { $exclude } else { 'none' }

if ($alerts.Contains('ignoreIds')) {
    $ids = Join-List $alerts['ignoreIds']
    $options['ignoreIds'] = if ($ids) { $ids } else { 'none' }
}
if ($alerts.Contains('doneStates')) {
    $states = Join-List $alerts['doneStates']
    if ($states) { $options['doneStates'] = $states }
}

$testerState = "$($alerts['testerState'])".Trim()
$options['testerState'] = if ($testerState) { $testerState } else { 'Resolved' }
$testerField = "$($alerts['testerField'])".Trim()
$options['testerField'] = if ($testerField) { $testerField } else { 'Custom.Tester' }

# Roles: one tab field lists the identity fields; extra done states are those the roles add on top of doneStates.
if ($alerts.Contains('roles') -and $alerts['roles']) {
    $roleFields = @(); $roleExtra = @()
    $topDone = if ($alerts.Contains('doneStates')) { @($alerts['doneStates']) } else { @() }
    foreach ($name in $alerts['roles'].Keys) {
        $role = $alerts['roles'][$name]
        if ($role['field']) { $roleFields += [string]$role['field'] }
        foreach ($st in @($role['doneStates'])) { if ($st -and ($topDone -notcontains $st) -and ($roleExtra -notcontains $st)) { $roleExtra += [string]$st } }
    }
    if ($roleFields.Count) { $options['roleFields'] = ($roleFields -join ', ') }
    if ($roleExtra.Count) { $options['roleDoneStates'] = ($roleExtra -join ', ') }
}

$events = [ordered]@{
    alertAssigned      = 'assigned'
    alertPrReplies     = 'prReplies'
    alertReviewer      = 'reviewer'
    alertFailedBuild   = 'failedBuild'
    alertMergeConflict = 'mergeConflict'
    alertMention       = 'mention'
    alertChildItems    = 'childItems'
    alertTester        = 'tester'
}
$alertEvents = $alerts['events']
foreach ($name in $events.Keys) {
    $value = if ($alertEvents) { $alertEvents[$events[$name]] } else { $null }
    $options[$name] = -not (($value -eq $false) -or ("$value" -eq 'false'))
}

$json = $options | ConvertTo-Json -Depth 5
Write-Output ('"options": ' + $json)

if ($Write) {
    if ($null -eq $settings) { $settings = [ordered]@{} }
    if (Test-Path -LiteralPath $SettingsPath) { Copy-Item -LiteralPath $SettingsPath -Destination "$SettingsPath.bak" -Force }
    if (-not $settings.Contains('pluginConfigs') -or $null -eq $settings['pluginConfigs']) { $settings['pluginConfigs'] = [ordered]@{} }
    $configs = $settings['pluginConfigs']
    if (-not $configs.Contains($pluginKey) -or $null -eq $configs[$pluginKey]) { $configs[$pluginKey] = [ordered]@{} }
    $entry = $configs[$pluginKey]
    $merged = [ordered]@{}
    if ($entry['options']) { foreach ($k in $entry['options'].Keys) { $merged[$k] = $entry['options'][$k] } }
    foreach ($k in $options.Keys) { $merged[$k] = $options[$k] }
    $entry['options'] = $merged
    $out = $settings | ConvertTo-Json -Depth 100
    $null = $out | ConvertFrom-Json -AsHashtable
    [IO.File]::WriteAllText($SettingsPath, $out + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    Write-Host "Updated $SettingsPath (backup: $SettingsPath.bak)"
}
