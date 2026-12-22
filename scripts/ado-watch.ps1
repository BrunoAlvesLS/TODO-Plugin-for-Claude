<#
.SYNOPSIS
  Read-only Azure DevOps watcher for the TODO pane.

.DESCRIPTION
  Runs from Windows Task Scheduler (Windows PowerShell 5.1). It never writes to Azure DevOps:
  every call is a GET, apart from WIQL queries, which are POSTed but only read.
  It checks what needs the signed-in person right now, writes that list to inbox.json (read by
  the TODO pane), and shows one Windows toast when something new appears.

  Settings:  %USERPROFILE%\.claude\todo-pane\alerts.json   (edit this to change behaviour)
  Output:    %USERPROFILE%\.claude\todo-pane\inbox.json, watch-state.json, watch.log

.PARAMETER DryRun
  Print the result instead of writing files; no toast.

.PARAMETER TestToast
  Only raise a test toast, then exit.

.PARAMETER Detect
  Print likely organization/project pairs as JSON for the pane's setup screen, then exit.

.PARAMETER Cwd
  With -Detect: the open folder, whose git remotes are checked first.
#>
param(
    [switch]$DryRun,
    [switch]$TestToast,
    [switch]$Detect,
    [string]$Cwd = ''
)

# Strict mode is deliberately off: ADO and settings objects omit properties freely and the
# checks below rely on a missing property reading as $null.
$ErrorActionPreference = 'Stop'

$AdoResource = '499b84ac-1321-427f-aa17-267ca6975798'
$DefaultAzPath = 'C:\Program Files\Microsoft SDKs\Azure\CLI2\wbin\az.cmd'
$PowerShellAppId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
$DoneStates = "'Closed','Done','Removed','Resolved','Completed'"
$MaxLogBytes = 200KB
$WorkItemBatchSize = 150
$AuthToastIntervalHours = 12

$Dir = Join-Path $env:USERPROFILE '.claude\todo-pane'
$SettingsPath = Join-Path $Dir 'alerts.json'
$StatePath = Join-Path $Dir 'watch-state.json'
$InboxPath = Join-Path $Dir 'inbox.json'
$LogPath = Join-Path $Dir 'watch.log'
$HeartbeatPath = Join-Path $Dir 'heartbeat.txt'
$HeartbeatFreshSeconds = 150

# ---------------------------------------------------------------------------------------------
# Local helpers
# ---------------------------------------------------------------------------------------------

# "[org] " while an additional organization is read, so its log lines say which one; empty otherwise.
$LogPrefix = ''

function Write-Log([string]$Text) {
    $Text = "$script:LogPrefix$Text"
    if ($DryRun) { Write-Host $Text; return }
    try {
        if (-not (Test-Path $Dir)) { New-Item -ItemType Directory -Path $Dir -Force | Out-Null }
        if ((Test-Path $LogPath) -and ((Get-Item $LogPath).Length -gt $MaxLogBytes)) { Remove-Item $LogPath -Force }
        Add-Content -Path $LogPath -Value ("{0:s} {1}" -f (Get-Date), $Text)
    } catch {}
}

# Anything not caught below would otherwise end the scheduled run without a trace in watch.log.
trap {
    Write-Log "fatal: $($_.Exception.Message)"
    exit 1
}

function Show-Toast([string]$Title, [string]$Body, [string]$Url) {
    try {
        [void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        [void][Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
        $t = [System.Security.SecurityElement]::Escape($Title)
        $b = [System.Security.SecurityElement]::Escape($Body)
        $launch = ''
        if ($Url) { $launch = ' activationType="protocol" launch="' + [System.Security.SecurityElement]::Escape($Url) + '"' }
        $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
        $xml.LoadXml("<toast$launch><visual><binding template=`"ToastGeneric`"><text>$t</text><text>$b</text></binding></visual></toast>")
        $toast = New-Object Windows.UI.Notifications.ToastNotification $xml
        # Toasts must carry a registered app id; Windows PowerShell's own one is always present.
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($PowerShellAppId).Show($toast)
        return $true
    } catch {
        Write-Log "toast failed: $($_.Exception.Message)"
        return $false
    }
}

function Read-Json([string]$Path, $Default) {
    if (-not (Test-Path $Path)) { return $Default }
    try {
        $raw = Get-Content -Path $Path -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw)) { return $Default }
        return ($raw | ConvertFrom-Json)
    } catch { return $Default }
}

# Write to a temp file and swap it in, so the pane never reads a half-written file.
function Write-JsonAtomic([string]$Path, $Value) {
    $tmp = "$Path.tmp"
    ($Value | ConvertTo-Json -Depth 8) | Set-Content -Path $tmp -Encoding UTF8
    Move-Item -Path $tmp -Destination $Path -Force
}

function Get-AzPath($Settings) {
    if ($Settings -and $Settings.az -and (Test-Path ([string]$Settings.az))) { return [string]$Settings.az }
    $cmd = Get-Command az -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    if (Test-Path $DefaultAzPath) { return $DefaultAzPath }
    return $null
}

# Returns an ADO access token from the Azure CLI sign-in, or $null when signed out.
function Get-AdoToken([string]$AzPath) {
    $token = (& $AzPath account get-access-token --resource $AdoResource --query accessToken -o tsv 2>$null)
    if ($token) { return [string]$token }
    return $null
}

# ---------------------------------------------------------------------------------------------
# One-shot modes
# ---------------------------------------------------------------------------------------------

if ($TestToast) {
    $ok = Show-Toast 'TODO pane' 'Test alert. If you can read this, alerts will reach you.' 'https://dev.azure.com'
    Write-Host ("toast shown: {0}" -f $ok)
    exit 0
}

$settings = Read-Json $SettingsPath $null

# -Detect: print likely organization/project pairs as JSON, for the setup screen. Read only.
if ($Detect) {
    $suggestions = New-Object System.Collections.ArrayList
    function Add-Suggestion([string]$Org, [string]$Project) {
        $pair = ([uri]::UnescapeDataString($Org) + '/' + [uri]::UnescapeDataString($Project))
        if (-not $suggestions.Contains($pair)) { [void]$suggestions.Add($pair) }
    }
    $authFailed = $false
    try {
        # 1. The Azure DevOps address in the git remote of the open folder
        if ($Cwd -and (Test-Path $Cwd)) {
            $git = Get-Command git -ErrorAction SilentlyContinue
            if ($git) {
                $remotes = ''
                try {
                    # git writes to stderr for a folder that is not a repo; that is not an error here.
                    $ErrorActionPreference = 'Continue'
                    $remotes = (& git -C $Cwd remote -v 2>$null) -join "`n"
                } catch {} finally { $ErrorActionPreference = 'Stop' }
                $remotePatterns = @(
                    'dev\.azure\.com/([^/\s@]+)/([^/\s]+)/_git/',
                    'ssh\.dev\.azure\.com:v3/([^/\s]+)/([^/\s]+)/',
                    '([^./\s@]+)\.visualstudio\.com/(?:DefaultCollection/)?([^/\s]+)/_git/'
                )
                foreach ($pattern in $remotePatterns) {
                    foreach ($m in [regex]::Matches($remotes, $pattern)) { Add-Suggestion $m.Groups[1].Value $m.Groups[2].Value }
                }
            }
        }
        # 2. The organizations of the signed-in person, and their projects
        if ($suggestions.Count -eq 0) {
            $az = Get-AzPath $settings
            if (-not $az) { throw 'no az' }
            $t = Get-AdoToken $az
            if (-not $t) { $authFailed = $true; throw 'no token' }
            $hd = @{ Authorization = "Bearer $t" }
            $me = Invoke-RestMethod -Uri 'https://app.vssps.visualstudio.com/_apis/profile/profiles/me?api-version=7.1' -Headers $hd
            $accts = Invoke-RestMethod -Uri "https://app.vssps.visualstudio.com/_apis/accounts?memberId=$($me.id)&api-version=7.1" -Headers $hd
            foreach ($acct in @($accts.value | Select-Object -First 4)) {
                try {
                    $ps = Invoke-RestMethod -Uri "https://dev.azure.com/$($acct.accountName)/_apis/projects?`$top=6&api-version=7.1" -Headers $hd
                    foreach ($p in @($ps.value)) { Add-Suggestion $acct.accountName $p.name }
                } catch {}
            }
        }
    } catch { [Console]::Error.WriteLine("detect: $($_.Exception.Message)") }
    ([ordered]@{ suggestions = @($suggestions | Select-Object -First 8); authFailed = $authFailed } | ConvertTo-Json -Compress)
    exit 0
}

# ---------------------------------------------------------------------------------------------
# Settings
# ---------------------------------------------------------------------------------------------

if (-not $settings -or -not $settings.organization) {
    Write-Log 'alerts.json is missing or has no organization; nothing to do'
    Write-Host 'No settings yet. Set up alerts from the TODO pane.'
    exit 0
}
# "organization" is the primary organization; an optional "organizations" list adds more. Every setting below is
# read once and applies to every organization alike; the list of names is the only per-organization input.
$PrimaryOrg = ([string]$settings.organization).Trim()
$OrgList = @($PrimaryOrg)
foreach ($o in @($settings.organizations)) {
    $name = ([string]$o).Trim()
    if (-not $name) { continue }
    if (@($OrgList | Where-Object { $_ -ieq $name }).Count -gt 0) { continue }
    # The name becomes part of task keys ("type:org:id") and of URLs, so it must be a plain organization name.
    if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$') { Write-Log "organizations: '$name' is not an organization name; skipped"; continue }
    $OrgList += $name
}
$MultiOrg = ($OrgList.Count -gt 1)
# Everything is read organization-wide. An optional "projects" list limits tickets, mentions and PRs to those
# projects. The older single "project" key is no longer needed and is ignored.
$Projects = @()
if ($settings.projects) { $Projects = @($settings.projects | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ } | Sort-Object -Unique) }
# Optional "Restrict to repository(s)" filter: comma-separated repository names (or Project/Repository). Empty = every repository.
$RepoFilter = @(([string]$settings.repository) -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^(all|none)$' })
function Test-RepoWanted($pr) {
    if ($RepoFilter.Count -eq 0) { return $true }
    $name = [string]$pr.repository.name
    $full = "$($pr.repository.project.name)/$name"
    foreach ($f in $RepoFilter) { if ($f -ieq $name -or $f -ieq $full) { return $true } }
    return $false
}
$WindowDays = 30
if ($settings.windowDays) { $WindowDays = [int]$settings.windowDays }

# An event is on unless alerts.json turns it off explicitly.
function Test-EventEnabled([string]$Name) {
    if ($settings.events -and ($settings.events.PSObject.Properties.Name -contains $Name)) { return [bool]$settings.events.$Name }
    return $true
}
# Process-specific names, overridable in alerts.json. Values go into WIQL, so single quotes are doubled.
function ConvertTo-WiqlLiteral([string]$Value) { return "'" + $Value.Replace("'", "''") + "'" }
$TesterState = 'Resolved'
if (([string]$settings.testerState).Trim()) { $TesterState = ([string]$settings.testerState).Trim() }
$FieldNamePattern = '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$'
$TesterField = 'Custom.Tester'
if (([string]$settings.testerField).Trim() -match $FieldNamePattern) { $TesterField = ([string]$settings.testerField).Trim() }
function ConvertTo-WiqlStateList($States) {
    $list = @($States | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
    if ($list.Count -eq 0) { return $null }
    return (($list | ForEach-Object { ConvertTo-WiqlLiteral $_ }) -join ',')
}
$DoneStateList = @('Closed', 'Done', 'Removed', 'Resolved', 'Completed')
$doneList = ConvertTo-WiqlStateList $settings.doneStates
if ($doneList) {
    $DoneStates = $doneList
    $DoneStateList = @($settings.doneStates | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
}
# Parent states that stop the new-child check. Without the key: the done states minus the tester state, so a bug
# filed under a ticket that is ready to test (Resolved by default) is still listed. A present key is used as written.
if ($settings.PSObject.Properties.Name -contains 'childParentDoneStates') {
    $ChildParentDone = ConvertTo-WiqlStateList $settings.childParentDoneStates
} else {
    $ChildParentDone = ConvertTo-WiqlStateList @($DoneStateList | Where-Object { $_ -ine $TesterState })
}

# Work item types never listed or alerted on (default Epic and Feature; [] lists every type).
$ExcludeTypes = @('Epic', 'Feature')
if ($settings.PSObject.Properties.Name -contains 'excludeTypes') { $ExcludeTypes = @($settings.excludeTypes | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ }) }
function Get-TypeExclusion([string]$Prefix = '') {
    if ($ExcludeTypes.Count -eq 0) { return '' }
    $list = ($ExcludeTypes | ForEach-Object { ConvertTo-WiqlLiteral $_ }) -join ','
    return " AND $Prefix[System.WorkItemType] NOT IN ($list)"
}

# Limits a work item query to the listed projects; empty unless alerts.json has an explicit "projects" list.
function Get-ProjectScope([string]$Prefix = '') {
    if ($Projects.Count -eq 0) { return '' }
    $list = ($Projects | ForEach-Object { ConvertTo-WiqlLiteral $_ }) -join ','
    return " AND $Prefix[System.TeamProject] IN ($list)"
}

# Optional roles: the identity fields that make a ticket mine, each with its own state rule.
# "states" lists the only states it shows in; otherwise "doneStates" (or the top-level list) hides it.
$Roles = @()
if ($settings.roles) {
    foreach ($p in $settings.roles.PSObject.Properties) {
        $field = ([string]$p.Value.field).Trim()
        if ($field -notmatch $FieldNamePattern) { Write-Log "role $($p.Name): invalid field '$field'; skipped"; continue }
        $show = ConvertTo-WiqlStateList $p.Value.states
        $hide = ConvertTo-WiqlStateList $p.Value.doneStates
        if ($show) { $op = 'IN'; $states = $show }
        else { $op = 'NOT IN'; $states = if ($hide) { $hide } else { $DoneStates } }
        $Roles += [pscustomobject]@{ name = $p.Name; field = $field; op = $op; states = $states }
    }
}

# Without usable roles, the assignee alone counts, hiding the top-level done states.
# $Prefix is '' for a work item query and '[Source].' for a link query.
function Get-RoleClauses([string]$Prefix = '') {
    $roles = $script:Roles
    if (-not $roles -or $roles.Count -eq 0) { $roles = @([pscustomobject]@{ name = 'assignee'; field = 'System.AssignedTo'; op = 'NOT IN'; states = $DoneStates }) }
    foreach ($r in $roles) {
        [pscustomobject]@{ name = $r.name; clause = "$Prefix[$($r.field)] = @Me AND $Prefix[System.State] $($r.op) ($($r.states))" }
    }
}
# Each organization starts from these and drops the projects and role fields it does not have.
$ConfiguredProjects = $Projects
$ConfiguredRoles = $Roles
$ignore = @()
if ($settings.ignoreIds) { $ignore = @($settings.ignoreIds | ForEach-Object { [string]$_ }) }

# Quiet hours: "22:00-07:00" means no toast (the inbox still updates). The range may wrap midnight.
$quiet = $false
if ($settings.quietHours -and ([string]$settings.quietHours) -match '^(\d\d):(\d\d)-(\d\d):(\d\d)$') {
    $now = (Get-Date).TimeOfDay
    $from = New-TimeSpan -Hours ([int]$Matches[1]) -Minutes ([int]$Matches[2])
    $to = New-TimeSpan -Hours ([int]$Matches[3]) -Minutes ([int]$Matches[4])
    if ($from -le $to) { $quiet = ($now -ge $from -and $now -lt $to) } else { $quiet = ($now -ge $from -or $now -lt $to) }
}

# ---------------------------------------------------------------------------------------------
# Sign-in
# ---------------------------------------------------------------------------------------------

try {
    $az = Get-AzPath $settings
    if (-not $az) { throw 'Azure CLI (az) not found' }
    $token = Get-AdoToken $az
    if (-not $token) { throw 'No Azure DevOps token. Run: az login' }
} catch {
    Write-Log "auth: $($_.Exception.Message)"
    # Remind at most every few hours, keeping the rest of the state untouched.
    $prev = Read-Json $StatePath $null
    $notifiedAuth = $false
    if ($prev -and $prev.authToastAt) { $notifiedAuth = (((Get-Date) - [datetime]$prev.authToastAt).TotalHours -lt $AuthToastIntervalHours) }
    if (-not $DryRun -and -not $notifiedAuth -and -not $quiet) {
        [void](Show-Toast 'TODO alerts paused' 'Sign in again with: az login' $null)
        $st = @{ authToastAt = (Get-Date).ToString('o') }
        if ($prev) { foreach ($p in $prev.PSObject.Properties) { if ($p.Name -ne 'authToastAt') { $st[$p.Name] = $p.Value } } }
        Write-JsonAtomic $StatePath $st
    }
    Write-Host "auth failed: $($_.Exception.Message)"
    exit 1
}

# ---------------------------------------------------------------------------------------------
# Azure DevOps reads
# ---------------------------------------------------------------------------------------------

$H = @{ Authorization = "Bearer $token" }
# Set per organization by the loop below; every read and link uses them.
$OrgName = $PrimaryOrg
$OrgTag = ''
$Base = "https://dev.azure.com/$OrgName"

# A sign-in or error page comes back as XML or an HTML string. Other strings pass: Windows
# PowerShell returns valid JSON with keys differing only in case as a plain string.
function Assert-JsonResponse($Response) {
    if ($Response -is [System.Xml.XmlDocument] -or ($Response -is [string] -and $Response.TrimStart().StartsWith('<'))) { throw 'Azure DevOps returned a web page instead of JSON' }
}

function Get-Ado([string]$Url) {
    $r = Invoke-RestMethod -Uri $Url -Method Get -Headers $H
    Assert-JsonResponse $r
    return $r
}

# WIQL only accepts POST, but it is a query: nothing in ADO changes.
function Invoke-Wiql([string]$Query) {
    $body = @{ query = $Query } | ConvertTo-Json
    $r = Invoke-RestMethod -Uri "$Base/_apis/wit/wiql?api-version=7.0" -Method Post -Headers $H -Body $body -ContentType 'application/json'
    Assert-JsonResponse $r
    return $r
}

function Get-WiqlIds([string]$Query, [int]$Max) {
    return @((Invoke-Wiql $Query).workItems | ForEach-Object { [int]$_.id } | Select-Object -First $Max)
}

function Get-WorkItems([int[]]$Ids) {
    if (-not $Ids -or $Ids.Count -eq 0) { return @() }
    $out = @()
    for ($i = 0; $i -lt $Ids.Count; $i += $WorkItemBatchSize) {
        $slice = $Ids[$i..([Math]::Min($i + $WorkItemBatchSize - 1, $Ids.Count - 1))] -join ','
        $r = Get-Ado "$Base/_apis/wit/workitems?ids=$slice&fields=System.Id,System.Title,System.WorkItemType,System.State,System.AssignedTo,System.Parent,System.TeamProject&api-version=7.0"
        $out += @($r.value)
    }
    return $out
}

# The project of a work item or PR, URL-encoded for use in a link or API path.
function Get-ProjectSegment($Project) { return [uri]::EscapeDataString([string]$Project) }
function Get-WorkItemUrl([int]$Id, $Project) { return "$Base/$(Get-ProjectSegment $Project)/_workitems/edit/$Id" }
function Get-PrApiUrl([string]$RepoId, $PrId, $Project) { return "$Base/$(Get-ProjectSegment $Project)/_apis/git/repositories/$RepoId/pullrequests/$PrId" }
function Get-PrWebUrl([string]$RepoId, $PrId, $Project) { return "$Base/$(Get-ProjectSegment $Project)/_git/$RepoId/pullrequest/$PrId" }

# Active PRs matching a search (creatorId=... or reviewerId=...) across the whole organization, limited to the "projects" list when there is one.
function Get-ActivePrs([string]$Criteria) {
    $r = Get-Ado "$Base/_apis/git/pullrequests?searchCriteria.$Criteria&searchCriteria.status=active&`$top=100&api-version=7.1"
    $prs = @($r.value)
    if ($Projects.Count -gt 0) { $prs = @($prs | Where-Object { $Projects -contains [string]$_.repository.project.name }) }
    return $prs
}

function Test-AssignedToMe($WorkItem) {
    $assigned = $WorkItem.fields.'System.AssignedTo'
    return ($assigned -and ([string]$assigned.id -eq $myId))
}

# The comments of a PR thread that a person wrote and did not delete, oldest first.
function Get-ThreadComments($Thread) {
    return @($Thread.comments | Where-Object { $_.commentType -ne 'system' -and -not $_.isDeleted } | Sort-Object -Property id)
}

# Runs one WIQL per role, each isolated: a failing role is recorded and the others still count.
function Invoke-RoleQueries([string]$Section, [string]$Prefix, [scriptblock]$Query) {
    foreach ($rc in @(Get-RoleClauses $Prefix)) {
        try { & $Query $rc.clause }
        catch { $script:errors += "$Section/$($rc.name): $($_.Exception.Message)"; Write-Log "$Section/$($rc.name) failed: $($_.Exception.Message)" }
    }
}

# ---------------------------------------------------------------------------------------------
# Task keys. The primary organization keeps the original "type:id" keys; every other organization
# gets "type:org:id" (org in lower case), so equal numbers in two organizations never collide.
# ---------------------------------------------------------------------------------------------

function Get-OrgTag([string]$Org) {
    if ($Org -ieq $PrimaryOrg) { return '' }
    return $Org.ToLowerInvariant()
}
function New-ItemKey([string]$Kind, $Id) {
    if ($script:OrgTag) { return "${Kind}:$($script:OrgTag):$Id" }
    return "${Kind}:$Id"
}
# The organization tag of a key: '' for the primary organization's "type:id".
function Get-KeyOrgTag([string]$Key) {
    $parts = $Key -split ':'
    if ($parts.Count -ge 3) { return $parts[1] }
    return ''
}

# Tickets already listed through a role need no second entry as tester or child.
function Test-ListedAsMine($WorkItem) {
    if (Test-EventEnabled 'assigned') { return $items.ContainsKey((New-ItemKey 'wi-assigned' $WorkItem.id)) }
    return (Test-AssignedToMe $WorkItem)
}

function Add-Item([string]$Key, [string]$Type, [string]$Title, [string]$Url, [string]$Rev) {
    # Keys end in the work item or PR id, which is what ignoreIds lists.
    $id = ($Key -split ':')[-1]
    if ($ignore -contains $id) { return }
    if ($script:OrgTag) { $Title = "[$($script:OrgName)] $Title" }
    $items[$Key] = [ordered]@{ key = $Key; type = $Type; title = $Title; url = $Url; rev = $Rev }
}

function Invoke-Section([string]$Name, [scriptblock]$Block) {
    try { & $Block } catch { $script:errors += "${Name}: $($_.Exception.Message)"; Write-Log "${Name} failed: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------------------------------------
# Collect what needs me in the current organization ($Base). Each section is isolated: a failure is
# recorded in $errors and the rest still run. Anything thrown out of here fails the organization as
# a whole. No projects of the list in the organization sets $orgSkipped instead.
# ---------------------------------------------------------------------------------------------

function Invoke-OrgReads {
    $conn = Get-Ado "$Base/_apis/connectionData?api-version=7.0-preview"
    $script:myId = [string]$conn.authenticatedUser.id
    $script:myName = [string]$conn.authenticatedUser.providerDisplayName

    # A project name that does not exist makes Azure DevOps reject every ticket query that lists it, so drop unknown names first.
    # If the project list itself cannot be read, keep the names as written.
    if ($script:Projects.Count -gt 0) {
        $noneExist = $false
        try {
            $existing = @()
            $skip = 0
            do {
                $page = @((Get-Ado "$Base/_apis/projects?`$top=100&`$skip=$skip&api-version=7.1").value | ForEach-Object { [string]$_.name })
                $existing += $page
                $skip += 100
            } while ($page.Count -eq 100)
            $unknown = @($script:Projects | Where-Object { $existing -notcontains $_ })
            if ($unknown.Count -gt 0) { Write-Log "projects: not found in $script:OrgName, ignored: $($unknown -join ', ')" }
            $script:Projects = @($script:Projects | Where-Object { $existing -contains $_ })
            if ($script:Projects.Count -eq 0) {
                Write-Log 'projects: none of the listed projects exist; nothing to do'
                $noneExist = $true
            }
        } catch { Write-Log "projects: could not check the list ($($_.Exception.Message)); using it as written" }
        if ($noneExist) { $script:orgSkipped = $true; return }
    }

    # A WIQL naming a field that does not exist fails as a whole (TF51005), so drop such roles first.
    if ($script:Roles.Count -gt 0) {
        try {
            $known = @{}
            foreach ($f in @((Get-Ado "$Base/_apis/wit/fields?api-version=7.0").value)) { $known[[string]$f.referenceName] = $f }
            $script:Roles = @($script:Roles | Where-Object {
                $f = $known[$_.field]
                if (-not $f) { Write-Log "role $($_.name): field $($_.field) not found; skipped"; return $false }
                if (-not $f.isIdentity) { Write-Log "role $($_.name): field $($_.field) is not an identity field; skipped"; return $false }
                return $true
            })
            if ($script:Roles.Count -eq 0) { Write-Log 'roles: none usable; falling back to the assignee' }
        } catch { Write-Log "roles: field check failed ($($_.Exception.Message)); using all roles" }
    }

    # 1. Tickets I hold a role on (by default: assigned to me)
    if (Test-EventEnabled 'assigned') { Invoke-Section 'assigned' {
        $found = @(Invoke-RoleQueries 'assigned' '' {
            param($Clause)
            Get-WiqlIds "SELECT [System.Id] FROM WorkItems WHERE $Clause$(Get-TypeExclusion)$(Get-ProjectScope) AND [System.ChangedDate] >= @Today - $WindowDays ORDER BY [System.ChangedDate] DESC" 100
        })
        $ids = @($found | Select-Object -Unique | Select-Object -First 100)
        foreach ($w in (Get-WorkItems $ids)) {
            Add-Item (New-ItemKey 'wi-assigned' $w.id) 'assigned' "$($w.fields.'System.WorkItemType') $($w.id): $($w.fields.'System.Title')" (Get-WorkItemUrl $w.id $w.fields.'System.TeamProject') ''
        }
    } }

    # 1b. Tickets where I am the tester (testerField, default Custom.Tester) and the state is testerState (default Resolved = ready to test).
    if (Test-EventEnabled 'tester') { Invoke-Section 'tester' {
        $testerStateLiteral = ConvertTo-WiqlLiteral $TesterState
        $ids = @(Get-WiqlIds "SELECT [System.Id] FROM WorkItems WHERE [$TesterField] = @Me AND [System.State] = $testerStateLiteral$(Get-TypeExclusion)$(Get-ProjectScope) AND [System.ChangedDate] >= @Today - $WindowDays ORDER BY [System.ChangedDate] DESC" 100)
        foreach ($w in (Get-WorkItems $ids)) {
            if (Test-ListedAsMine $w) { continue }
            Add-Item (New-ItemKey 'wi-tester' $w.id) 'tester' "Test $($w.fields.'System.WorkItemType') $($w.id): $($w.fields.'System.Title')" (Get-WorkItemUrl $w.id $w.fields.'System.TeamProject') ''
        }
    } }

    # 2. New child bugs/tasks under my tickets
    if (Test-EventEnabled 'childItems') { Invoke-Section 'childItems' {
        # $ChildParentDone: parent states that stop the child check (childParentDoneStates; by default the done states
        # minus the tester state), so a bug filed under a Resolved ticket of mine is listed. Empty: the role's own done states apply.
        $rel = @(Invoke-RoleQueries 'childItems' '[Source].' {
            param($Clause)
            if ($ChildParentDone) { $Clause = $Clause -replace '\[Source\]\.\[System\.State\] (NOT )?IN \(.*\)$', "[Source].[System.State] NOT IN ($ChildParentDone)" }
            $q = "SELECT [System.Id] FROM WorkItemLinks WHERE $Clause$(Get-TypeExclusion '[Source].')$(Get-TypeExclusion '[Target].')$(Get-ProjectScope '[Source].')$(Get-ProjectScope '[Target].') AND [System.Links.LinkType] = 'System.LinkTypes.Hierarchy-Forward' AND [Target].[System.State] NOT IN ($DoneStates) AND [Target].[System.CreatedDate] >= @Today - $WindowDays MODE (MustContain)"
            (Invoke-Wiql $q).workItemRelations | Where-Object { $_.source -and $_.target }
        })
        $parentOf = @{}
        foreach ($r in $rel) { $parentOf[[int]$r.target.id] = [int]$r.source.id }
        $ids = @($parentOf.Keys | Select-Object -First 100)
        foreach ($w in (Get-WorkItems $ids)) {
            if (Test-ListedAsMine $w) { continue }
            Add-Item (New-ItemKey 'wi-child' $w.id) 'child' "New $($w.fields.'System.WorkItemType') $($w.id) under ticket $($parentOf[[int]$w.id]): $($w.fields.'System.Title')" (Get-WorkItemUrl $w.id $w.fields.'System.TeamProject') ''
        }
    } }

    # 3. Mentions in work item comments, still unanswered
    if (Test-EventEnabled 'mention') { Invoke-Section 'mention' {
        $ids = @(Get-WiqlIds "SELECT [System.Id] FROM WorkItems WHERE [System.Id] IN (@RecentMentions)$(Get-ProjectScope) AND [System.ChangedDate] >= @Today - 15 ORDER BY [System.ChangedDate] DESC" 20)
        $byId = @{}
        foreach ($x in (Get-WorkItems $ids)) { $byId[[int]$x.id] = $x }
        foreach ($id in $ids) {
            # The comments endpoint needs the ticket's own project.
            $w = $byId[[int]$id]
            if (-not $w) { continue }
            $c = Get-Ado "$Base/$(Get-ProjectSegment $w.fields.'System.TeamProject')/_apis/wit/workItems/$id/comments?api-version=7.0-preview.3"
            $comments = @($c.comments | Sort-Object -Property id)
            # The latest comment that names me (mine included, as a reminder to myself); any later comment of mine answers it.
            $mentionIdx = -1
            for ($i = 0; $i -lt $comments.Count; $i++) {
                $text = [string]$comments[$i].text
                $namesMe = ($text -match [regex]::Escape($myId)) -or ($myName -and ($text -match [regex]::Escape($myName)))
                if ($namesMe) { $mentionIdx = $i }
            }
            if ($mentionIdx -lt 0) { continue }
            # Ignore stale mentions: a later bulk edit can make an old ticket look recently changed.
            if (([datetime]$comments[$mentionIdx].createdDate) -lt (Get-Date).AddDays(-15)) { continue }
            $answered = $false
            for ($i = $mentionIdx + 1; $i -lt $comments.Count; $i++) { if ($comments[$i].createdBy.id -eq $myId) { $answered = $true } }
            if ($answered) { continue }
            Add-Item (New-ItemKey 'wi-mention' $id) 'mention' "$(if ($comments[$mentionIdx].createdBy.id -eq $myId) { 'You mentioned yourself' } else { "$($comments[$mentionIdx].createdBy.displayName) mentioned you" }) on $($w.fields.'System.WorkItemType') ${id}: $($w.fields.'System.Title')" (Get-WorkItemUrl $id $w.fields.'System.TeamProject') ([string]$comments[$mentionIdx].id)
        }
    } }

    # 4. My PRs: replies, failing builds and merge conflicts
    $script:myPrs = @()
    if ((Test-EventEnabled 'prReplies') -or (Test-EventEnabled 'failedBuild') -or (Test-EventEnabled 'mergeConflict')) { Invoke-Section 'myPrs' {
        $script:myPrs = @(Get-ActivePrs "creatorId=$myId" | Where-Object { Test-RepoWanted $_ })
    } }
    foreach ($pr in $script:myPrs) {
        $prId = $pr.pullRequestId
        $repoId = $pr.repository.id
        $prApi = Get-PrApiUrl $repoId $prId $pr.repository.project.name
        $prUrl = Get-PrWebUrl $repoId $prId $pr.repository.project.name
        if (Test-EventEnabled 'prReplies') { Invoke-Section "prReplies $prId" {
            $threads = @((Get-Ado "$prApi/threads?api-version=7.1").value)
            $count = 0; $maxId = 0; $who = ''
            foreach ($t in $threads) {
                if ($t.isDeleted -or $t.status -ne 'active') { continue }
                $texts = @(Get-ThreadComments $t)
                if ($texts.Count -eq 0) { continue }
                $last = $texts[-1]
                if ($last.author.id -eq $myId) { continue }
                $count++
                if ([int]$last.id -gt $maxId) { $maxId = [int]$last.id }
                $who = [string]$last.author.displayName
            }
            if ($count -gt 0) {
                Add-Item (New-ItemKey 'pr-reply' $prId) 'prReply' "PR !${prId}: $count thread(s) from $who need your reply - $($pr.title)" $prUrl ([string]$maxId)
            }
        } }
        if (Test-EventEnabled 'mergeConflict') {
            $conflictKey = New-ItemKey 'pr-conflict' $prId
            $conflictRev = [string]$pr.lastMergeSourceCommit.commitId + '/' + [string]$pr.lastMergeTargetCommit.commitId
            $conflictTitle = "PR !${prId}: merge conflicts with $(($pr.targetRefName -replace '^refs/heads/','')) - $($pr.title)"
            if ($pr.mergeStatus -eq 'conflicts') {
                Add-Item $conflictKey 'conflict' $conflictTitle $prUrl $conflictRev
            } elseif ($pr.mergeStatus -eq 'queued' -or $pr.mergeStatus -eq 'notSet') {
                # ADO reports queued/notSet while it recomputes the merge; keep an open conflict open instead of flapping.
                $prevState = $script:orgPrev
                if ($prevState -and $prevState.seen -and ($prevState.seen.PSObject.Properties.Name -contains $conflictKey)) {
                    Add-Item $conflictKey 'conflict' $conflictTitle $prUrl ([string]$prevState.seen.$conflictKey)
                }
            }
        }
        if (Test-EventEnabled 'failedBuild') { Invoke-Section "failedBuild $prId" {
            # Latest status per context; coverage checks are informational and ignored.
            $buildKey = New-ItemKey 'pr-build' $prId
            $st = @((Get-Ado "$prApi/statuses?api-version=7.1").value)
            $latest = $st | Group-Object { "$($_.context.genre)/$($_.context.name)" } | ForEach-Object { $_.Group | Sort-Object -Property creationDate | Select-Object -Last 1 }
            $bad = @($latest | Where-Object { ($_.state -eq 'failed' -or $_.state -eq 'error') -and ([string]$_.description -notmatch 'coverage') })
            if ($bad.Count -gt 0) {
                Add-Item $buildKey 'build' "PR !${prId}: build failing ($($bad[0].description))" $prUrl ([string]$bad[0].id)
            }
            # Build validation policies report here, not under statuses.
            if (-not $items.ContainsKey($buildKey)) {
                $projId = $pr.repository.project.id
                $art = [uri]::EscapeDataString("vstfs:///CodeReview/CodeReviewId/$projId/$prId")
                $evals = @((Get-Ado "$Base/$projId/_apis/policy/evaluations?artifactId=$art&api-version=7.1-preview.1").value)
                $failedBuilds = @($evals | Where-Object { $_.configuration.type.displayName -eq 'Build' -and ($_.status -eq 'rejected' -or $_.status -eq 'broken') })
                if ($failedBuilds.Count -gt 0) {
                    $fb = $failedBuilds[0]
                    $buildId = [string]$fb.context.buildId
                    $name = [string]$fb.configuration.settings.displayName
                    if (-not $name) { $name = 'build policy' }
                    Add-Item $buildKey 'build' "PR !${prId}: build failing ($name)" $prUrl $buildId
                }
            }
        } }
    }

    # 5. PRs where I am a reviewer and have not voted
    if (Test-EventEnabled 'reviewer') { Invoke-Section 'reviewer' {
        foreach ($pr in @(Get-ActivePrs "reviewerId=$myId")) {
            if (-not (Test-RepoWanted $pr)) { continue }
            if ($pr.createdBy.id -eq $myId) { continue }
            $me = $pr.reviewers | Where-Object { $_.id -eq $myId } | Select-Object -First 1
            if (-not $me -or $me.vote -ne 0) { continue }
            $prId = $pr.pullRequestId
            $repoId = $pr.repository.id
            $prApi = Get-PrApiUrl $repoId $prId $pr.repository.project.name
            $threads = @((Get-Ado "$prApi/threads?api-version=7.1").value)
            $myDates = @()
            $unanswered = 0
            foreach ($t in $threads) {
                $mine = $false
                foreach ($c in @($t.comments)) { if ($c.author.id -eq $myId -and $c.commentType -ne 'system') { $myDates += [datetime]$c.publishedDate; $mine = $true } }
                # My thread still active with me as the last commenter: the author has not answered it yet.
                if ($mine -and -not $t.isDeleted -and $t.status -eq 'active') {
                    $texts = @(Get-ThreadComments $t)
                    if ($texts.Count -gt 0 -and $texts[-1].author.id -eq $myId) { $unanswered++ }
                }
            }
            $rev = ''
            if ($myDates.Count -gt 0) {
                # Already reviewed: only ask again after a new push, and not while my comments wait on the author.
                $iters = @((Get-Ado "$prApi/iterations?api-version=7.1").value)
                $lastIter = $iters | Sort-Object -Property createdDate | Select-Object -Last 1
                $lastPush = [datetime]$lastIter.createdDate
                if (($myDates | Sort-Object | Select-Object -Last 1) -ge $lastPush) { continue }
                if ($unanswered -gt 0) { continue }
                # A changing rev reopens the task even if I closed it by hand.
                $rev = [string]$lastIter.id
            }
            $verb = if ($myDates.Count -gt 0) { 'Re-review' } else { 'Review' }
            Add-Item (New-ItemKey 'pr-review' $prId) 'review' "$verb PR !${prId} from $($pr.createdBy.displayName): $($pr.title)" (Get-PrWebUrl $repoId $prId $pr.repository.project.name) $rev
        }
    } }
}

# ---------------------------------------------------------------------------------------------
# Read every organization and diff each against what was seen before
# ---------------------------------------------------------------------------------------------

# The primary organization's state is the top-level seen/baseline/emptySince (the original shape);
# every other organization has its own block under "orgs", keyed by its tag.
$prevAll = Read-Json $StatePath $null
function Get-OrgPrevState([string]$Tag) {
    if (-not $Tag) { return $prevAll }
    if ($prevAll -and $prevAll.orgs -and ($prevAll.orgs.PSObject.Properties.Name -contains $Tag)) { return $prevAll.orgs.$Tag }
    return $null
}
# The previous inbox, to carry an organization's items forward when it cannot be read this run.
$prevInbox = Read-Json $InboxPath $null
$prevInboxItems = @()
if ($prevInbox -and $prevInbox.items) { $prevInboxItems = @($prevInbox.items) }

$out = @()
$newOnes = @()
$allErrors = @()
$primaryFailed = $false
$primaryFirstRun = $false
$primaryState = $null
$stateOrgs = [ordered]@{}
$carriedOrgs = @()
$user = $null

foreach ($OrgName in $OrgList) {
    $OrgTag = Get-OrgTag $OrgName
    $LogPrefix = if ($OrgTag) { "[$OrgName] " } else { '' }
    $Base = "https://dev.azure.com/$OrgName"
    $Projects = $ConfiguredProjects
    $Roles = $ConfiguredRoles
    $orgPrev = Get-OrgPrevState $OrgTag
    $items = @{}
    $errors = @()
    $myId = ''
    $myName = ''
    $orgSkipped = $false
    $orgFailure = $null
    try { $null = Invoke-OrgReads } catch { $orgFailure = $_.Exception.Message }

    if (-not $MultiOrg) {
        # One organization: the original behaviour, stop without writing anything.
        if ($orgFailure) { Write-Log "fatal: $orgFailure"; exit 1 }
        if ($orgSkipped) { Write-Host 'None of the projects in alerts.json exist in the organization.'; exit 1 }
    }

    if ($orgFailure -or $orgSkipped) {
        # Not read this run: its items and its seen/baseline state stay as they were, so nothing of it closes or alerts.
        if ($orgFailure) {
            Write-Log "organization failed, previous items kept: $orgFailure"
            $allErrors += "${LogPrefix}organization: $orgFailure"
            if (-not $OrgTag) { $primaryFailed = $true }
        } else {
            Write-Log 'organization skipped this run, previous items kept'
        }
        $carriedOrgs += $OrgName
        foreach ($pi in $prevInboxItems) { if ((Get-KeyOrgTag ([string]$pi.key)) -eq $OrgTag) { $out += $pi } }
        if ($orgPrev -and $null -ne $orgPrev.seen) {
            $block = [ordered]@{ seen = $orgPrev.seen; baseline = $orgPrev.baseline; emptySince = $orgPrev.emptySince }
            if ($OrgTag) { $stateOrgs[$OrgTag] = $block } else { $primaryState = $block }
        }
        continue
    }

    if (-not $OrgTag -or -not $user) { $user = $myName }
    $firstRun = ($null -eq $orgPrev -or $null -eq $orgPrev.seen)
    if (-not $OrgTag) { $primaryFirstRun = $firstRun }
    $seen = @{}
    if (-not $firstRun) { foreach ($p in $orgPrev.seen.PSObject.Properties) { $seen[$p.Name] = [string]$p.Value } }
    # A run that finds nothing at all while items were open is more likely a silent ADO hiccup than
    # everything resolved at once: treat it as failed, and believe it only after 15 minutes of it.
    $emptySince = $null
    if (-not $firstRun -and $errors.Count -eq 0 -and $items.Count -eq 0 -and $seen.Count -gt 0) {
        $since = if ($orgPrev.emptySince) { [datetime]$orgPrev.emptySince } else { Get-Date }
        if (((Get-Date) - $since).TotalMinutes -lt 15) {
            $errors += "empty: 0 items while $($seen.Count) were seen; treated as failed"
            $emptySince = $since.ToString('o')
        }
    }
    $failedSections = ($errors.Count -gt 0)
    foreach ($e in $errors) { $allErrors += "$LogPrefix$e" }
    if ($failedSections -and -not $OrgTag) { $primaryFailed = $true }

    # Baseline = present on the organization's first run and untouched since; the pane does not add those as tasks.
    $orgOut = @()
    foreach ($k in $items.Keys) {
        $it = $items[$k]
        $baseline = $false
        if ($firstRun) { $baseline = $true }
        elseif ($seen.ContainsKey($k) -and $seen[$k] -eq $it.rev) { $baseline = ($orgPrev.baseline -and ($orgPrev.baseline.PSObject.Properties.Name -contains $k)) }
        else { $newOnes += $it }
        $it['baseline'] = $baseline
        $orgOut += $it
    }
    $out += $orgOut
    # Only the primary organization's failures make the inbox incomplete (the original rule). Another organization's
    # failed sections instead carry its previous items forward, so the pane never closes them on a hiccup.
    if ($failedSections -and $OrgTag) {
        foreach ($pi in $prevInboxItems) {
            $pk = [string]$pi.key
            if ((Get-KeyOrgTag $pk) -eq $OrgTag -and -not $items.ContainsKey($pk)) { $out += $pi }
        }
    }

    # Keep an item's baseline flag while it stays untouched; anything new or changed loses it.
    $newSeen = [ordered]@{}
    $newBase = [ordered]@{}
    foreach ($it in $orgOut) {
        $newSeen[$it.key] = $it.rev
        if ($it.baseline) { $newBase[$it.key] = $true }
    }
    # When a section failed, keep what was seen before so a hiccup does not look like "resolved then new".
    if ($failedSections -and -not $firstRun) {
        foreach ($k in $seen.Keys) {
            if ($newSeen.Contains($k)) { continue }
            $newSeen[$k] = $seen[$k]
            # Keep the baseline flag too, otherwise a failed run turns every silently tracked item into a new task on the next run.
            if ($orgPrev.baseline -and ($orgPrev.baseline.PSObject.Properties.Name -contains $k)) { $newBase[$k] = $true }
        }
    }
    $block = [ordered]@{ seen = $newSeen; baseline = $newBase; emptySince = $emptySince }
    if ($OrgTag) { $stateOrgs[$OrgTag] = $block } else { $primaryState = $block }
}
$LogPrefix = ''
$OrgTag = ''
if ($null -eq $user) { $user = if ($prevInbox -and $prevInbox.user) { [string]$prevInbox.user } else { '' } }

$result = [ordered]@{
    updated  = (Get-Date).ToString('o')
    user     = $user
    complete = (-not $primaryFailed)
    errors   = $allErrors
    items    = $out
}

$orgSummary = ''
if ($MultiOrg) { $orgSummary = ", orgs={0}, carried=[{1}]" -f $OrgList.Count, ($carriedOrgs -join ' ') }

if ($DryRun) {
    $result | ConvertTo-Json -Depth 6
    Write-Host ("new since last run: {0}; first run: {1}; total open: {2}{3}" -f $newOnes.Count, $primaryFirstRun, $out.Count, $orgSummary)
    exit 0
}

# ---------------------------------------------------------------------------------------------
# Write inbox and state, then alert
# ---------------------------------------------------------------------------------------------

if (-not (Test-Path $Dir)) { New-Item -ItemType Directory -Path $Dir -Force | Out-Null }
Write-JsonAtomic $InboxPath $result

$state = [ordered]@{}
if ($primaryState) {
    $state['seen'] = $primaryState.seen
    $state['baseline'] = $primaryState.baseline
}
$state['updated'] = (Get-Date).ToString('o')
$state['emptySince'] = $null
if ($primaryState) { $state['emptySince'] = $primaryState.emptySince }
if ($stateOrgs.Count -gt 0) { $state['orgs'] = $stateOrgs }
Write-JsonAtomic $StatePath $state

# An open Claude session writes heartbeat.txt (epoch ms) every sync and raises its own alert for
# the tasks it adds, so this toast is skipped while that heartbeat is fresh.
$sessionAlive = $false
try {
    if (Test-Path $HeartbeatPath) {
        $beat = [int64]((Get-Content -Path $HeartbeatPath -Raw).Trim())
        $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        $sessionAlive = (($nowMs - $beat) -ge 0 -and ($nowMs - $beat) -lt ($HeartbeatFreshSeconds * 1000))
    }
} catch {}

if ($newOnes.Count -gt 0 -and -not $quiet -and -not $sessionAlive) {
    $first = $newOnes[0]
    $title = if ($newOnes.Count -eq 1) { 'New on your list' } else { "$($newOnes.Count) new on your list" }
    $body = $first.title
    if ($newOnes.Count -gt 1) { $body = $body + " (+$($newOnes.Count - 1) more)" }
    [void](Show-Toast $title $body $first.url)
}
$byType = (@($out | Group-Object { $_.type } | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ' ')
Write-Log ("ok: {0} open, {1} new, first={2}, errors={3}, sessionAlive={4}, types=[{5}]{6}" -f $out.Count, $newOnes.Count, $primaryFirstRun, $allErrors.Count, $sessionAlive, $byType, $orgSummary)
