<#
.SYNOPSIS
  Fills blank Settings-tab fields of this plugin with their defaults, once per upgrade.

.DESCRIPTION
  The desktop app keeps the plugin's Settings-tab values in Claude's settings.json under
  pluginConfigs["todo-pane" or "todo-pane@..."].options. Fields added or given a default in a later
  version stay blank there for existing installs. This script sets every userConfig field of
  plugin.json that has a "default" and whose option is missing, null or whitespace to that default,
  in every todo-pane entry. A value that is filled in is never changed; nothing else is touched.

  Only when something changed: settings.json is copied to settings.json.bak, then rewritten
  atomically (temp file, then move) as UTF-8 without BOM. Missing or invalid settings.json, or no
  todo-pane entry: nothing happens.

  Runs on Windows PowerShell 5.1. Its JSON reader (JavaScriptSerializer) keeps arrays, empty arrays,
  nesting and text exactly, unlike 5.1's ConvertFrom-Json/ConvertTo-Json; under PowerShell 7 the
  script hands itself to powershell.exe.

.PARAMETER PluginJson
  The plugin's .claude-plugin/plugin.json.

.PARAMETER SettingsPath
  Claude's settings.json. Default: %USERPROFILE%\.claude\settings.json
#>
param(
    [Parameter(Mandatory = $true)][string]$PluginJson,
    [string]$SettingsPath = (Join-Path $env:USERPROFILE '.claude\settings.json')
)

$ErrorActionPreference = 'Stop'

if ($PSVersionTable.PSEdition -eq 'Core') {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -PluginJson $PluginJson -SettingsPath $SettingsPath
    exit $LASTEXITCODE
}

Add-Type -AssemblyName System.Web.Extensions
$serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$serializer.MaxJsonLength = [int]::MaxValue
$serializer.RecursionLimit = 1000

function Read-JsonText([string]$Path) {
    $text = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
    return $text.TrimStart([char]0xFEFF)
}

function Test-Blank($Value) {
    return ($null -eq $Value) -or (($Value -is [string]) -and [string]::IsNullOrWhiteSpace($Value))
}

# JSON text for one value, indented by two spaces per level. Strings keep non-ASCII characters as they are.
function ConvertTo-JsonText($Value, [int]$Level) {
    $pad = '  ' * ($Level + 1)
    $end = '  ' * $Level
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [bool]) { if ($Value) { return 'true' } else { return 'false' } }
    if ($Value -is [string]) {
        if ($Value -notmatch '[\x00-\x1f"\\]') { return '"' + $Value + '"' }
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.Append('"')
        foreach ($ch in $Value.ToCharArray()) {
            switch ($ch) {
                '"' { [void]$sb.Append('\"') }
                '\' { [void]$sb.Append('\\') }
                "`n" { [void]$sb.Append('\n') }
                "`r" { [void]$sb.Append('\r') }
                "`t" { [void]$sb.Append('\t') }
                "`b" { [void]$sb.Append('\b') }
                "`f" { [void]$sb.Append('\f') }
                default {
                    if ([int]$ch -lt 0x20) { [void]$sb.Append(('\u{0:x4}' -f [int]$ch)) }
                    else { [void]$sb.Append($ch) }
                }
            }
        }
        [void]$sb.Append('"')
        return $sb.ToString()
    }
    if ($Value -is [System.Collections.IDictionary]) {
        if ($Value.Count -eq 0) { return '{}' }
        $parts = @()
        foreach ($k in $Value.Keys) { $parts += ($pad + (ConvertTo-JsonText ([string]$k) 0) + ': ' + (ConvertTo-JsonText $Value[$k] ($Level + 1))) }
        return "{`n" + ($parts -join ",`n") + "`n$end}"
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $list = @($Value)
        if ($list.Count -eq 0) { return '[]' }
        $parts = @()
        foreach ($v in $list) { $parts += ($pad + (ConvertTo-JsonText $v ($Level + 1))) }
        return "[`n" + ($parts -join ",`n") + "`n$end]"
    }
    if ($Value -is [double] -or $Value -is [single]) { return $Value.ToString('R', [Globalization.CultureInfo]::InvariantCulture) }
    return ([IFormattable]$Value).ToString($null, [Globalization.CultureInfo]::InvariantCulture)
}

if (-not (Test-Path -LiteralPath $SettingsPath)) { Write-Output 'fill-settings-defaults: no settings.json; nothing to do'; exit 0 }
try {
    $settingsText = Read-JsonText $SettingsPath
    $settings = $serializer.DeserializeObject($settingsText)
} catch { Write-Output "fill-settings-defaults: settings.json is not valid JSON; nothing to do"; exit 0 }
if (-not ($settings -is [System.Collections.IDictionary]) -or -not $settings.ContainsKey('pluginConfigs') -or -not ($settings['pluginConfigs'] -is [System.Collections.IDictionary])) {
    Write-Output 'fill-settings-defaults: no todo-pane entry; nothing to do'; exit 0
}

$plugin = $serializer.DeserializeObject((Read-JsonText $PluginJson))
$defaults = [ordered]@{}
foreach ($name in $plugin['userConfig'].Keys) {
    $field = $plugin['userConfig'][$name]
    if ($field -is [System.Collections.IDictionary] -and $field.ContainsKey('default')) { $defaults[$name] = $field['default'] }
}

$configs = $settings['pluginConfigs']
$report = @()
$entries = 0
foreach ($key in @($configs.Keys)) {
    if ($key -ne 'todo-pane' -and -not $key.StartsWith('todo-pane@')) { continue }
    $entry = $configs[$key]
    if (-not ($entry -is [System.Collections.IDictionary])) { continue }
    $entries++
    if (-not $entry.ContainsKey('options') -or $null -eq $entry['options']) {
        $entry['options'] = New-Object 'System.Collections.Generic.Dictionary[string,object]'
    }
    $options = $entry['options']
    if (-not ($options -is [System.Collections.IDictionary])) { continue }
    $filled = @()
    foreach ($name in $defaults.Keys) {
        $current = $null
        if ($options.ContainsKey($name)) { $current = $options[$name] }
        if (Test-Blank $current) {
            $options[$name] = $defaults[$name]
            $filled += $name
        }
    }
    if ($filled.Count -gt 0) { $report += "$key [$($filled -join ', ')]" }
}

if ($entries -eq 0) { Write-Output 'fill-settings-defaults: no todo-pane entry; nothing to do'; exit 0 }
if ($report.Count -eq 0) { Write-Output 'fill-settings-defaults: nothing blank; no change'; exit 0 }

$newline = if ($settingsText.EndsWith("`n")) { "`n" } else { '' }
$out = (ConvertTo-JsonText $settings 0) + $newline
# The new text must read back as JSON before it replaces the file.
$null = $serializer.DeserializeObject($out)
Copy-Item -LiteralPath $SettingsPath -Destination "$SettingsPath.bak" -Force
$tmp = "$SettingsPath.tmp"
[IO.File]::WriteAllText($tmp, $out, (New-Object System.Text.UTF8Encoding($false)))
Move-Item -LiteralPath $tmp -Destination $SettingsPath -Force
Write-Output ("fill-settings-defaults: filled " + ($report -join '; '))
