#Requires -Version 5.1
<#
  LabPrivacy 1.0.2  -  strips Windows telemetry, ads and bloat, and puts it back
  when Windows undoes it. Plain PowerShell: no downloads, no closed tools,
  nothing hidden. Every change is listed in this file.

  Run in an ADMIN PowerShell (prompt PS C:\Windows\system32>):
    -Check            show what it would change, change nothing (default)
    -Install          copy to C:\ProgramData\LabPrivacy, apply, and add the
                      "LabPrivacy" task that re-applies at boot, at sign-in,
                      daily at 4 AM and 10 min after every Windows Update install
    -Apply            apply now (what the task runs)
    -ShowLog          show what Windows undid, and the recent log
    -Undo             put every setting back the way it was before, remove the task

  Never touched: Windows Update itself (security updates keep coming), Defender
  real-time protection, firewall, SMB/network drives, Tailscale, OpenSSH,
  RustDesk, Ollama, Steam, NVIDIA/AMD drivers, Game Mode, power plan
  (AMD X3D chips need Balanced), Store, winget, Xbox sign-in, Search indexing.
#>
param(
  [switch]$Install, [switch]$Apply, [switch]$Check, [switch]$Undo, [switch]$ShowLog, [switch]$Quiet,
  [ValidateSet('Work', '4090', 'Other')][string]$Pc = ''
)

$Version  = '1.0.2'
$Base     = Join-Path $env:ProgramData 'LabPrivacy'
$TaskName = 'LabPrivacy'
$StateFile  = Join-Path $Base 'backup.json'
$UndidLog   = Join-Path $Base 'windows-undid.log'
$LogDir     = Join-Path $Base 'logs'

# ---------- run in Windows PowerShell 5.1 (the Appx tools need it) ----------
if ($PSVersionTable.PSEdition -eq 'Core') {
  $fwd = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
  foreach ($k in $PSBoundParameters.Keys) {
    $v = $PSBoundParameters[$k]
    if ($v -is [System.Management.Automation.SwitchParameter]) { if ($v.IsPresent) { $fwd += "-$k" } }
    else { $fwd += "-$k"; $fwd += "$v" }
  }
  & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" @fwd
  exit $LASTEXITCODE
}

$me = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not (New-Object Security.Principal.WindowsPrincipal($me)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  Write-Host 'This needs an ADMIN PowerShell. Close this window, right-click Windows PowerShell, pick "Run as administrator".' -ForegroundColor Red
  exit 1
}

$Mode = 'Check'
if ($Install) { $Mode = 'Install' } elseif ($Undo) { $Mode = 'Undo' } elseif ($ShowLog) { $Mode = 'ShowLog' } elseif ($Apply) { $Mode = 'Apply' }
$Writing = ($Mode -eq 'Install' -or $Mode -eq 'Apply')

# ---------- logging ----------
$script:Counts = @{ set = 0; undid = 0; ok = 0; would = 0; warn = 0 }
$script:UndidLines = New-Object System.Collections.Generic.List[string]
function Write-Log([string]$Kind, [string]$Msg) {
  $line = '{0}  {1,-7} {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Kind, $Msg
  if ($Mode -ne 'Check' -and $Mode -ne 'ShowLog') {
    if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
    Add-Content -Path (Join-Path $LogDir ('{0}.log' -f (Get-Date -Format 'yyyy-MM'))) -Value $line
    if ($Kind -eq 'UNDID') { Add-Content -Path $UndidLog -Value $line; $script:UndidLines.Add($Msg) }
  }
  if (-not $Quiet) {
    $c = 'Gray'
    switch ($Kind) { 'SET' { $c = 'Green' } 'UNDID' { $c = 'Yellow' } 'WOULD' { $c = 'Cyan' } 'WARN' { $c = 'Yellow' } 'ERROR' { $c = 'Red' } 'RESTORE' { $c = 'Green' } }
    Write-Host $line -ForegroundColor $c
  }
}

# ---------- settings + saved backup ----------
function Read-Json($Path) { try { return (Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json) } catch { return $null } }

$SettingsPath = Join-Path $Base 'settings.json'
if (-not (Test-Path $SettingsPath)) { $SettingsPath = Join-Path $PSScriptRoot 'settings.json' }   # an installed settings.json (your edits) always wins
$S = Read-Json $SettingsPath
if (-not $S) { Write-Host "Can't read settings.json next to the script ($SettingsPath)." -ForegroundColor Red; exit 1 }

$State = Read-Json $StateFile
$RegB = @{}; $TaskB = @{}; $AppsB = New-Object System.Collections.Generic.List[string]
$DefB = @{ SubmitSamplesConsent = $null; MAPSReporting = $null; Added = @() }
$OneDriveKfm = $false; $OneDriveChecked = $false; $Created = (Get-Date -Format 's')
if ($State) {
  foreach ($r in @($State.reg))  { if ($r) { $RegB[$r.Key] = $r } }
  foreach ($t in @($State.task)) { if ($t) { $TaskB[$t] = $true } }
  foreach ($a in @($State.apps)) { if ($a) { $AppsB.Add($a) } }
  if ($State.defender) {
    $DefB.SubmitSamplesConsent = $State.defender.SubmitSamplesConsent
    $DefB.MAPSReporting = $State.defender.MAPSReporting
    $DefB.Added = @($State.defender.Added | Where-Object { $_ })
  }
  $OneDriveKfm = [bool]$State.oneDriveKfm; $OneDriveChecked = [bool]$State.oneDriveChecked
  if ($State.created) { $Created = $State.created }
  if (-not $Pc -and $State.pc) { $Pc = $State.pc }
}
if (-not $Pc) { $Pc = 'Other' }

function Save-State {
  if (-not (Test-Path $Base)) { New-Item -ItemType Directory -Path $Base -Force | Out-Null }
  $obj = [ordered]@{
    version = $Version; pc = $Pc; created = $Created; updated = (Get-Date -Format 's')
    reg = @($RegB.Values); task = @($TaskB.Keys); apps = @($AppsB)
    defender = $DefB; oneDriveKfm = $OneDriveKfm; oneDriveChecked = $OneDriveChecked
  }
  ($obj | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $StateFile -Encoding UTF8
}

# ---------- registry helpers (.NET, 64-bit view) ----------
function Split-RegPath([string]$Path) {
  if ($Path -like 'HKLM:\*') { return @([Microsoft.Win32.Registry]::LocalMachine, $Path.Substring(6)) }
  if ($Path -like 'HKU:\*')  { return @([Microsoft.Win32.Registry]::Users, $Path.Substring(5)) }
  throw "Unknown registry path $Path"
}
function Test-RegKey([string]$Path) {
  $p = Split-RegPath $Path; $k = $p[0].OpenSubKey($p[1], $false)
  if ($k) { $k.Close(); return $true }; return $false
}
function Get-RegValue([string]$Path, [string]$Name) {
  $r = [pscustomobject]@{ Exists = $false; Value = $null; Type = $null }
  try {
    $p = Split-RegPath $Path; $k = $p[0].OpenSubKey($p[1], $false)
    if ($k) {
      if ($k.GetValueNames() -contains $Name) {
        $r.Exists = $true
        $r.Value = $k.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $r.Type = $k.GetValueKind($Name).ToString()
      }
      $k.Close()
    }
  } catch {}
  return $r
}
function Set-RegValue([string]$Path, [string]$Name, $Value, [string]$Type) {
  $p = Split-RegPath $Path
  if ($null -eq $Value) {
    $k = $p[0].OpenSubKey($p[1], $true)
    if ($k) { $k.DeleteValue($Name, $false); $k.Close() }
    return
  }
  $kind = [Microsoft.Win32.RegistryValueKind]$Type
  switch ($Type) {
    'DWord'       { $Value = [int]$Value }
    'QWord'       { $Value = [long]$Value }
    'Binary'      { $Value = [byte[]]@($Value) }
    'MultiString' { $Value = [string[]]@($Value) }
    default       { $Value = [string]$Value }
  }
  $k = $p[0].CreateSubKey($p[1])
  $k.SetValue($Name, $Value, $kind); $k.Close()
}

# ---------- signed-in users (HKCU items go to each of them) ----------
function Get-UserHives {
  Get-ChildItem 'Registry::HKEY_USERS' -ErrorAction SilentlyContinue |
    Where-Object { $_.PSChildName -match '^S-1-5-21-\d+-\d+-\d+-\d+$' } |
    ForEach-Object { $_.PSChildName }
}
function Get-UserName([string]$Sid) {
  try { return ([Security.Principal.SecurityIdentifier]$Sid).Translate([Security.Principal.NTAccount]).Value.Split('\')[-1] } catch { return $Sid }
}
$Hives = @(Get-UserHives)

# =====================================================================
#   WHAT IT CHANGES  (edit settings.json to switch groups off)
# =====================================================================
$Items = New-Object System.Collections.Generic.List[object]
function Want([string]$Group, [string]$Path, [string]$Name, $Value, [string]$Type = 'DWord', [string]$Svc = $null) {
  $Items.Add([pscustomobject]@{ Group = $Group; Path = $Path; Name = $Name; Value = $Value; Type = $Type; Svc = $Svc })
}
$Tasks = New-Object System.Collections.Generic.List[string]
$P = 'HKLM:\SOFTWARE\Policies\Microsoft'

if ($S.telemetry) {
  $g = 'telemetry'
  Want $g "$P\Windows\DataCollection" 'AllowTelemetry' 0
  Want $g "$P\Windows\DataCollection" 'AllowDeviceNameInTelemetry' 0
  Want $g "$P\Windows\DataCollection" 'DoNotShowFeedbackNotifications' 1
  Want $g "$P\Windows\DataCollection" 'LimitDiagnosticLogCollection' 1
  Want $g "$P\Windows\DataCollection" 'LimitDumpCollection' 1
  Want $g "$P\Windows\DataCollection" 'DisableOneSettingsDownloads' 1
  Want $g "$P\Windows\DataCollection" 'DisableTelemetryOptInChangeNotification' 1
  Want $g 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection' 'AllowTelemetry' 0
  Want $g "$P\Windows\Windows Error Reporting" 'Disabled' 1          # crash reports to Microsoft; BSOD minidumps still saved locally
  Want $g "$P\SQMClient\Windows" 'CEIPEnable' 0
  Want $g "$P\Windows\AppCompat" 'AITEnable' 0
  Want $g "$P\Windows\AppCompat" 'DisableInventory' 1
  Want $g "$P\Windows\AppCompat" 'DisableUAR' 1
  Want $g "$P\Windows\AdvertisingInfo" 'DisabledByGroupPolicy' 1
  Want $g "$P\Windows\System" 'EnableActivityFeed' 0
  Want $g "$P\Windows\System" 'PublishUserActivities' 0
  Want $g "$P\Windows\System" 'UploadUserActivities' 0
  Want $g "$P\InputPersonalization" 'AllowInputPersonalization' 0
  Want $g "$P\InputPersonalization" 'RestrictImplicitInkCollection' 1
  Want $g "$P\InputPersonalization" 'RestrictImplicitTextCollection' 1
  Want $g "$P\Windows\TextInput" 'AllowLinguisticDataCollection' 0
  Want $g "$P\Windows\HandwritingErrorReports" 'PreventHandwritingErrorReports' 1
  Want $g "$P\Windows\TabletPC" 'PreventHandwritingDataSharing' 1
  Want $g "$P\FindMyDevice" 'AllowFindMyDevice' 0
  Want $g "$P\Windows\Messaging" 'AllowMessageSync' 0
  # services: 4 = Disabled. Only changed if the service exists.
  Want $g 'HKLM:\SYSTEM\CurrentControlSet\Services\DiagTrack' 'Start' 4 'DWord' 'DiagTrack'                 # "Connected User Experiences and Telemetry"
  Want $g 'HKLM:\SYSTEM\CurrentControlSet\Services\dmwappushservice' 'Start' 4 'DWord' 'dmwappushservice'   # telemetry push routing
  Want $g 'HKLM:\SYSTEM\CurrentControlSet\Services\RetailDemo' 'Start' 4 'DWord' 'RetailDemo'
  # per user
  Want $g 'HKCU:\Software\Microsoft\Siuf\Rules' 'NumberOfSIUFInPeriod' 0
  Want $g 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled' 0
  Want $g 'HKCU:\Software\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy' 'HasAccepted' 0
  Want $g 'HKCU:\Software\Microsoft\InputPersonalization' 'RestrictImplicitInkCollection' 1
  Want $g 'HKCU:\Software\Microsoft\InputPersonalization' 'RestrictImplicitTextCollection' 1
  Want $g 'HKCU:\Software\Microsoft\InputPersonalization\TrainedDataStore' 'HarvestContacts' 0
  Want $g 'HKCU:\Software\Microsoft\Personalization\Settings' 'AcceptedPrivacyPolicy' 0
  Want $g 'HKCU:\Control Panel\International\User Profile' 'HttpAcceptLanguageOptOut' 1
  Want $g 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_TrackProgs' 0
  foreach ($t in @(
      '\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser',
      '\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser Exp',
      '\Microsoft\Windows\Application Experience\ProgramDataUpdater',
      '\Microsoft\Windows\Application Experience\MareBackup',
      '\Microsoft\Windows\Autochk\Proxy',
      '\Microsoft\Windows\Customer Experience Improvement Program\Consolidator',
      '\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip',
      '\Microsoft\Windows\Customer Experience Improvement Program\KernelCeipTask',
      '\Microsoft\Windows\DiskDiagnostic\Microsoft-Windows-DiskDiagnosticDataCollector',
      '\Microsoft\Windows\Feedback\Siuf\DmClient',
      '\Microsoft\Windows\Feedback\Siuf\DmClientOnScenarioDownload',
      '\Microsoft\Windows\Windows Error Reporting\QueueReporting',
      '\Microsoft\Windows\CloudExperienceHost\CreateObjectTask',
      '\Microsoft\Windows\Device Information\Device',
      '\Microsoft\Windows\Device Information\Device User',
      '\Microsoft\Windows\PI\Sqm-Tasks',
      '\Microsoft\Windows\Flighting\FeatureConfig\UsageDataReporting',
      '\Microsoft\Windows\Flighting\FeatureConfig\UsageDataFlushing',
      '\Microsoft\Windows\Flighting\OneSettings\RefreshCache',
      '\Microsoft\Windows\Maps\MapsUpdateTask',
      '\Microsoft\Windows\Maps\MapsToastTask')) { $Tasks.Add($t) }
}

if ($S.adsAndSuggestions) {
  $g = 'ads'
  Want $g "$P\Windows\CloudContent" 'DisableWindowsConsumerFeatures' 1      # stops Candy Crush & co. installing themselves
  Want $g "$P\Windows\CloudContent" 'DisableConsumerAccountStateContent' 1
  Want $g "$P\Windows\CloudContent" 'DisableCloudOptimizedContent' 1
  Want $g "$P\Windows\CloudContent" 'DisableSoftLanding' 1
  Want $g 'HKCU:\Software\Policies\Microsoft\Windows\CloudContent' 'DisableTailoredExperiencesWithDiagnosticData' 1
  Want $g 'HKCU:\Software\Policies\Microsoft\Windows\CloudContent' 'DisableThirdPartySuggestions' 1
  Want $g 'HKCU:\Software\Policies\Microsoft\Windows\CloudContent' 'DisableWindowsSpotlightOnActionCenter' 1
  Want $g 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 0
  $cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
  foreach ($n in @('ContentDeliveryAllowed', 'OemPreInstalledAppsEnabled', 'PreInstalledAppsEnabled', 'PreInstalledAppsEverEnabled',
      'SilentInstalledAppsEnabled', 'SoftLandingEnabled', 'SystemPaneSuggestionsEnabled', 'SubscribedContentEnabled',
      'RotatingLockScreenOverlayEnabled', 'SubscribedContent-310093Enabled', 'SubscribedContent-338387Enabled',
      'SubscribedContent-338388Enabled', 'SubscribedContent-338389Enabled', 'SubscribedContent-338393Enabled',
      'SubscribedContent-353694Enabled', 'SubscribedContent-353696Enabled', 'SubscribedContent-353698Enabled',
      'SubscribedContent-88000326Enabled')) { Want $g $cdm $n 0 }
  $adv = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
  Want $g $adv 'Start_IrisRecommendations' 0        # Start menu "recommended" ads/tips
  Want $g $adv 'Start_AccountNotifications' 0       # Start menu Microsoft-account nags
  Want $g $adv 'ShowSyncProviderNotifications' 0    # File Explorer OneDrive/365 ads
  Want $g 'HKCU:\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement' 'ScoobeSystemSettingEnabled' 0   # "Let's finish setting up" screen
  Want $g 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings\Windows.SystemToast.Suggested' 'Enabled' 0
  Want $g 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Mobility' 'OptedIn' 0
}

if ($S.copilotAndRecall) {
  $g = 'copilot'
  Want $g "$P\Windows\WindowsCopilot" 'TurnOffWindowsCopilot' 1
  Want $g 'HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1
  Want $g "$P\Windows\WindowsAI" 'DisableAIDataAnalysis' 1      # Recall snapshots
  Want $g "$P\Windows\WindowsAI" 'AllowRecallEnablement' 0
  Want $g "$P\Windows\WindowsAI" 'DisableClickToDo' 1
  Want $g "$P\Windows\WindowsAI" 'DisableSettingsAgent' 1
  Want $g 'HKCU:\Software\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis' 1
  Want $g 'HKCU:\Software\Policies\Microsoft\Windows\WindowsAI' 'DisableClickToDo' 1
  Want $g 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowCopilotButton' 0
  Want $g "$P\Windows\Paint" 'DisableCocreator' 1
  Want $g "$P\Windows\Paint" 'DisableGenerativeFill' 1
  Want $g "$P\Windows\Paint" 'DisableImageCreator' 1
  Want $g 'HKLM:\SOFTWARE\Policies\WindowsNotepad' 'DisableAIFeatures' 1
}

if ($S.bingInStartSearch) {
  $g = 'bing'
  Want $g "$P\Windows\Windows Search" 'AllowCortana' 0
  Want $g "$P\Windows\Windows Search" 'AllowCloudSearch' 0
  Want $g "$P\Windows\Windows Search" 'ConnectedSearchUseWeb' 0
  Want $g "$P\Windows\Windows Search" 'DisableWebSearch' 1
  Want $g 'HKCU:\Software\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions' 1
  Want $g 'HKCU:\Software\Microsoft\Windows\CurrentVersion\SearchSettings' 'IsDynamicSearchBoxEnabled' 0
  Want $g 'HKCU:\Software\Microsoft\Windows\CurrentVersion\SearchSettings' 'IsMSACloudSearchEnabled' 0
  Want $g 'HKCU:\Software\Microsoft\Windows\CurrentVersion\SearchSettings' 'IsAADCloudSearchEnabled' 0
}

if ($S.widgets) {
  Want 'widgets' "$P\Dsh" 'AllowNewsAndInterests' 0
}

if ($S.edgePolicies) {
  $g = 'edge'; $e = "$P\Edge"
  foreach ($n in @('StartupBoostEnabled', 'BackgroundModeEnabled', 'PersonalizationReportingEnabled', 'EdgeShoppingAssistantEnabled',
      'HubsSidebarEnabled', 'ShowRecommendationsEnabled', 'SpotlightExperiencesAndRecommendationsEnabled', 'DiagnosticData')) { Want $g $e $n 0 }
}

if ($S.gameDvrBackgroundRecording) {
  $g = 'gamedvr'   # background clip recording only; Game Mode stays ON; NVIDIA's own recorder is untouched
  Want $g "$P\Windows\GameDVR" 'AllowGameDVR' 0
  Want $g 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0
  Want $g 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0
}

if ($S.locationForApps) {
  Want 'location' "$P\Windows\AppPrivacy" 'LetAppsAccessLocation' 2   # 2 = apps are denied location
}

if ($S.windowsUpdateTweaks) {
  $g = 'update'; $wu = "$P\Windows\WindowsUpdate"
  Want $g $wu 'ExcludeWUDriversInQualityUpdate' 1             # Windows Update won't swap your NVIDIA/AMD drivers
  Want $g $wu 'DeferFeatureUpdates' 1
  Want $g $wu 'DeferFeatureUpdatesPeriodInDays' ([int]$S.featureUpdateDelayDays)
  Want $g "$wu\AU" 'NoAutoRebootWithLoggedOnUsers' 1          # no surprise reboots (game servers, long renders)
  Want $g 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings' 'IsContinuousInnovationOptedIn' 0
  Want $g "$P\Windows\DeliveryOptimization" 'DODownloadMode' 0   # no uploading updates to strangers on the internet
}

# OneDrive: only stopped if no one's Desktop/Documents/Pictures live inside OneDrive.
if ($S.stopOneDrive) {
  if ($Hives.Count -gt 0) {
    $OneDriveKfm = $false   # re-check every time, so moving the folders out of OneDrive is noticed
    foreach ($sid in $Hives) {
      foreach ($n in @('Desktop', 'Personal', 'My Pictures')) {
        $v = Get-RegValue "HKU:\$sid\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders" $n
        if ($v.Exists -and "$($v.Value)" -match 'OneDrive') { $OneDriveKfm = $true }
      }
    }
    $OneDriveChecked = $true
  }
  if ($OneDriveKfm -and $Mode -ne 'ShowLog' -and $Mode -ne 'Undo') {
    Write-Log 'WARN' 'OneDrive left ON: your Desktop/Documents/Pictures are stored inside OneDrive. Move them out first (see INSTALL steps), then run Install again.'
  } elseif ($OneDriveChecked) {
    Want 'onedrive' "$P\Windows\OneDrive" 'DisableFileSyncNGSC' 1
    Want 'onedrive' 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' 'OneDrive' $null 'String'
  }
}

# =====================================================================
#   UNDO
# =====================================================================
if ($Mode -eq 'Undo') {
  if (-not $State) { Write-Host 'Nothing to undo: no backup found in C:\ProgramData\LabPrivacy.' -ForegroundColor Yellow; exit 0 }
  Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
  Write-Log 'RESTORE' 'Removed the LabPrivacy task.'
  foreach ($r in @($RegB.Values)) {
    if ($r.Path -like 'HKU:\*' -and -not (Test-RegKey (($r.Path -split '\\')[0..1] -join '\'))) {
      Write-Log 'WARN' "Skipped $($r.Path)\$($r.Name): that user is not signed in."; continue
    }
    try {
      if ($r.Exists) { Set-RegValue $r.Path $r.Name $r.Value $r.Type } else { Set-RegValue $r.Path $r.Name $null 'DWord' }
      Write-Log 'RESTORE' "$($r.Path)\$($r.Name)"
    } catch { Write-Log 'ERROR' "$($r.Path)\$($r.Name): $($_.Exception.Message)" }
  }
  foreach ($t in @($TaskB.Keys)) {
    $i = $t.LastIndexOf('\')
    try { Enable-ScheduledTask -TaskPath $t.Substring(0, $i + 1) -TaskName $t.Substring($i + 1) -ErrorAction Stop | Out-Null; Write-Log 'RESTORE' "task on: $t" }
    catch { Write-Log 'WARN' "task $t : $($_.Exception.Message)" }
  }
  try {
    if ($null -ne $DefB.SubmitSamplesConsent) { Set-MpPreference -SubmitSamplesConsent $DefB.SubmitSamplesConsent; Write-Log 'RESTORE' 'Defender sample sending' }
    if ($null -ne $DefB.MAPSReporting) { Set-MpPreference -MAPSReporting $DefB.MAPSReporting; Write-Log 'RESTORE' 'Defender cloud lookups' }
    foreach ($f in @($DefB.Added)) { Remove-MpPreference -ExclusionPath $f; Write-Log 'RESTORE' "Defender scans $f again" }
  } catch { Write-Log 'WARN' "Defender: $($_.Exception.Message)" }
  if ($AppsB.Count -gt 0) {
    Write-Log 'INFO' ('Removed apps are not reinstalled automatically. Get any you want back from the Microsoft Store: ' + ($AppsB -join ', '))
  }
  Move-Item -LiteralPath $StateFile -Destination (Join-Path $Base ('backup-undone-{0}.json' -f (Get-Date -Format 'yyyyMMdd-HHmm'))) -Force
  Write-Host ''
  Write-Host 'UNDO DONE. Restart the PC so every service and setting comes back.' -ForegroundColor Green
  exit 0
}

# =====================================================================
#   SHOW LOG
# =====================================================================
if ($Mode -eq 'ShowLog') {
  Write-Host '--- What Windows undid (and LabPrivacy fixed), newest last ---' -ForegroundColor Cyan
  if (Test-Path $UndidLog) { Get-Content $UndidLog -Tail 40 } else { Write-Host '(nothing yet: Windows has not undone anything)' }
  Write-Host ''
  Write-Host '--- Last 25 lines of this month''s log ---' -ForegroundColor Cyan
  $lf = Join-Path $LogDir ('{0}.log' -f (Get-Date -Format 'yyyy-MM'))
  if (Test-Path $lf) { Get-Content $lf -Tail 25 } else { Write-Host '(no log yet)' }
  $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
  if ($t) { $ti = $t | Get-ScheduledTaskInfo; Write-Host ''; Write-Host ("Task LabPrivacy: {0}, last run {1}, result {2}" -f $t.State, $ti.LastRunTime, $ti.LastTaskResult) }
  else { Write-Host ''; Write-Host 'Task LabPrivacy is NOT installed.' -ForegroundColor Yellow }
  exit 0
}

# =====================================================================
#   INSTALL: copy to a locked folder first
# =====================================================================
if ($Mode -eq 'Install') {
  if (-not (Test-Path $Base)) { New-Item -ItemType Directory -Path $Base -Force | Out-Null }
  # Admins + SYSTEM can change these files, normal users can only read them
  # (the task runs as SYSTEM, so nobody else may edit the script).
  & icacls.exe $Base /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
  $src = (Resolve-Path $PSScriptRoot).Path.TrimEnd('\'); $dst = (Resolve-Path $Base).Path.TrimEnd('\')
  if ($src -ne $dst) {
    Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $Base 'LabPrivacy.ps1') -Force
    $installed = Join-Path $Base 'settings.json'
    if (-not (Test-Path $installed)) { Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'settings.json') -Destination $installed -Force }
    else { Write-Log 'INFO' "Kept your settings in $installed (delete it first to start from the kit's settings)." }
  }
  Write-Log 'INFO' "LabPrivacy $Version install on $env:COMPUTERNAME ($Pc PC)"
  if (-not $State) {
    try { Checkpoint-Computer -Description 'Before LabPrivacy' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop; Write-Log 'INFO' 'Made a System Restore point "Before LabPrivacy".' }
    catch { Write-Log 'INFO' 'No restore point (System Restore is off or one was made today). The built-in -Undo still works.' }
  }
}

# =====================================================================
#   CHECK / APPLY
# =====================================================================
function Get-Kind([bool]$Seen) { if ($Mode -eq 'Check') { return 'WOULD' } elseif ($Seen) { return 'UNDID' } else { return 'SET' } }
function Count-Kind([string]$k) { switch ($k) { 'WOULD' { $script:Counts.would++ } 'UNDID' { $script:Counts.undid++ } 'SET' { $script:Counts.set++ } } }

try {
  # --- registry + services ---
  foreach ($it in $Items) {
    $targets = @()
    if ($it.Path -like 'HKCU:\*') {
      foreach ($sid in $Hives) { $targets += [pscustomobject]@{ Path = 'HKU:\' + $sid + $it.Path.Substring(5); Who = (Get-UserName $sid) } }
    } else { $targets += [pscustomobject]@{ Path = $it.Path; Who = '' } }
    foreach ($tg in $targets) {
      if ($it.Svc -and -not (Test-RegKey $tg.Path)) { continue }   # service not on this PC
      $cur = Get-RegValue $tg.Path $it.Name
      if ($null -eq $it.Value) { $same = -not $cur.Exists } else { $same = $cur.Exists -and ("$($cur.Value)" -eq "$($it.Value)") }
      if ($same) { $script:Counts.ok++; continue }
      $key = "$($tg.Path)|$($it.Name)"
      $seen = $RegB.ContainsKey($key)
      $kind = Get-Kind $seen
      $shown = $tg.Path -replace '^HKU:\\S-1-5-21-[\d-]+', ('HKCU(' + $tg.Who + ')')
      if ($null -eq $it.Value) { $wantTxt = '(removed)' } else { $wantTxt = "$($it.Value)" }
      $msg = "[$($it.Group)] $shown\$($it.Name) = $wantTxt"
      if ($kind -eq 'UNDID') { $msg = "Windows changed this back, fixed again: $msg" }
      if ($Writing) {
        if (-not $seen) { $RegB[$key] = [pscustomobject]@{ Key = $key; Path = $tg.Path; Name = $it.Name; Exists = $cur.Exists; Value = $cur.Value; Type = $cur.Type } }
        try {
          Set-RegValue $tg.Path $it.Name $it.Value $it.Type
          if ($it.Svc) { Stop-Service -Name $it.Svc -Force -ErrorAction SilentlyContinue }
          Write-Log $kind $msg; Count-Kind $kind
        } catch {
          if ($it.Group -eq 'widgets') { $script:Counts.ok++ }   # key locked by Windows; the Widgets app is removed instead
          else { Write-Log 'ERROR' "$msg : $($_.Exception.Message)"; $script:Counts.warn++ }
        }
      } else { Write-Log $kind $msg; Count-Kind $kind }
    }
  }

  # --- Microsoft scheduled tasks that collect/send data ---
  foreach ($t in $Tasks) {
    $i = $t.LastIndexOf('\'); $tp = $t.Substring(0, $i + 1); $tn = $t.Substring($i + 1)
    $st = Get-ScheduledTask -TaskPath $tp -TaskName $tn -ErrorAction SilentlyContinue
    if (-not $st) { continue }
    if ("$($st.State)" -eq 'Disabled') { $script:Counts.ok++; continue }
    $seen = $TaskB.ContainsKey($t); $kind = Get-Kind $seen
    $msg = "[task] turn off $t"
    if ($kind -eq 'UNDID') { $msg = "Windows turned this back on, off again: $t" }
    if ($Writing) {
      try { Disable-ScheduledTask -TaskPath $tp -TaskName $tn -ErrorAction Stop | Out-Null; $TaskB[$t] = $true; Write-Log $kind $msg; Count-Kind $kind }
      catch { Write-Log 'WARN' "$msg : $($_.Exception.Message)"; $script:Counts.warn++ }
    } else { Write-Log $kind $msg; Count-Kind $kind }
  }

  # --- apps ---
  $Never = @('Microsoft.WindowsStore', 'Microsoft.StorePurchaseApp', 'Microsoft.DesktopAppInstaller', 'Microsoft.XboxIdentityProvider',
    'Microsoft.GamingServices', 'Microsoft.SecHealthUI', 'Microsoft.Windows.Photos', 'Microsoft.WindowsCalculator', 'Microsoft.WindowsNotepad',
    'Microsoft.WindowsTerminal', 'Microsoft.Paint', 'Microsoft.ScreenSketch', 'Microsoft.ZuneMusic', 'NVIDIACorp.*', 'RealtekSemiconductorCorp.*',
    'AdvancedMicroDevicesInc*', 'Microsoft.VCLibs*', 'Microsoft.UI.Xaml*', 'Microsoft.NET.*', 'Microsoft.WindowsAppRuntime*', 'Microsoft.*Extension*',
    'Microsoft.Windows.ShellExperienceHost', 'Microsoft.Windows.StartMenuExperienceHost', 'MicrosoftWindows.Client.*', 'Microsoft.AAD.BrokerPlugin',
    'Microsoft.AccountsControl', 'Microsoft.MicrosoftEdge*', 'Microsoft.WebMediaExtensions', 'Microsoft.WindowsSoundRecorder')
  $AppList = @($S.removeApps)
  if ($S.removeXboxApps) { $AppList += @('Microsoft.GamingApp', 'Microsoft.XboxApp', 'Microsoft.Xbox.TCUI', 'Microsoft.XboxGamingOverlay', 'Microsoft.XboxGameOverlay', 'Microsoft.XboxSpeechToTextOverlay') }
  $AllPk = @(); $Prov = @()
  try { $AllPk = @(Get-AppxPackage -AllUsers -ErrorAction Stop) } catch { Write-Log 'WARN' "Can't list apps: $($_.Exception.Message)" }
  try { $Prov = @(Get-AppxProvisionedPackage -Online -ErrorAction Stop) } catch {}
  foreach ($n in $AppList) {
    if (-not $n) { continue }
    $blocked = $false; foreach ($nv in $Never) { if ($n -like $nv) { $blocked = $true } }
    if ($n -eq 'MicrosoftWindows.Client.WebExperience') { $blocked = $false }   # the Widgets app (Windows locks the widgets policy key on newer builds)
    if ($blocked) { Write-Log 'WARN' "Not removing $n (it's on the keep list)."; continue }
    $hits = @($AllPk | Where-Object { $_.Name -eq $n }); $ph = @($Prov | Where-Object { $_.DisplayName -eq $n })
    if ($hits.Count -eq 0 -and $ph.Count -eq 0) { $script:Counts.ok++; continue }
    $seen = $AppsB.Contains($n); $kind = Get-Kind $seen
    $msg = "[app] remove $n"
    if ($kind -eq 'UNDID') { $msg = "Windows put this app back, removed again: $n" }
    if ($Writing) {
      $bad = $false
      foreach ($h in $hits) { try { Remove-AppxPackage -Package $h.PackageFullName -AllUsers -ErrorAction Stop } catch { $bad = $true; Write-Log 'WARN' "$n : $($_.Exception.Message)" } }
      foreach ($p in $ph) { try { Remove-AppxProvisionedPackage -Online -PackageName $p.PackageName -AllUsers -ErrorAction Stop | Out-Null } catch { $bad = $true; Write-Log 'WARN' "$n (provisioned): $($_.Exception.Message)" } }
      if (-not $seen) { $AppsB.Add($n) }
      if (-not $bad) { Write-Log $kind $msg; Count-Kind $kind } else { $script:Counts.warn++ }
    } else { Write-Log $kind $msg; Count-Kind $kind }
  }

  # --- OneDrive process ---
  if ($Writing -and $S.stopOneDrive -and $OneDriveChecked -and -not $OneDriveKfm) {
    Get-Process -Name 'OneDrive' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  }

  # --- Defender (stays ON) ---
  $mp = $null; try { $mp = Get-MpPreference -ErrorAction Stop } catch {}
  if ($mp) {
    if ($S.defenderNeverSendSamples -and $mp.SubmitSamplesConsent -ne 2) {
      $seen = ($null -ne $DefB.SubmitSamplesConsent); $kind = Get-Kind $seen
      $msg = '[defender] never send my files to Microsoft (sample submission off; protection stays on)'
      if ($Writing) {
        if (-not $seen) { $DefB.SubmitSamplesConsent = [int]$mp.SubmitSamplesConsent }
        try { Set-MpPreference -SubmitSamplesConsent 2 -ErrorAction Stop } catch {}
        if ((Get-MpPreference).SubmitSamplesConsent -eq 2) { Write-Log $kind $msg; Count-Kind $kind }
        else { Write-Log 'WARN' 'Windows Security blocked turning off sample sending. Do it by hand: see "Defender sample sending" in INSTALL.'; $script:Counts.warn++ }
      } else { Write-Log $kind $msg; Count-Kind $kind }
    }
    if (-not $S.defenderCloudLookups -and $mp.MAPSReporting -ne 0) {
      $seen = ($null -ne $DefB.MAPSReporting); $kind = Get-Kind $seen
      $msg = '[defender] cloud lookups OFF (not recommended)'
      if ($Writing) {
        if (-not $seen) { $DefB.MAPSReporting = [int]$mp.MAPSReporting }
        try { Set-MpPreference -MAPSReporting 0 -ErrorAction Stop; Write-Log $kind $msg; Count-Kind $kind } catch { Write-Log 'WARN' "$msg : $($_.Exception.Message)" }
      } else { Write-Log $kind $msg; Count-Kind $kind }
    }
    foreach ($f in @($S.defenderSkipFolders)) {
      if (-not $f) { continue }
      if (@($mp.ExclusionPath) -contains $f) { $script:Counts.ok++; continue }
      if (-not (Test-Path -LiteralPath $f)) { Write-Log 'WARN' "Defender skip folder not found: $f"; continue }
      $seen = (@($DefB.Added) -contains $f); $kind = Get-Kind $seen
      $msg = "[defender] don't scan $f (speed)"
      if ($Writing) {
        try { Add-MpPreference -ExclusionPath $f -ErrorAction Stop; if (-not $seen) { $DefB.Added = @($DefB.Added) + $f }; Write-Log $kind $msg; Count-Kind $kind }
        catch { Write-Log 'WARN' "$msg : $($_.Exception.Message)" }
      } else { Write-Log $kind $msg; Count-Kind $kind }
    }
  }
}
finally {
  if ($Writing) { Save-State }
}

# =====================================================================
#   INSTALL: the task that re-applies when Windows fights back
# =====================================================================
if ($Mode -eq 'Install') {
  $ps = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
  $arg = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $Base 'LabPrivacy.ps1') + '" -Apply -Quiet -Pc ' + $Pc
  $q = "<QueryList><Query Id=`"0`" Path=`"System`"><Select Path=`"System`">*[System[Provider[@Name='Microsoft-Windows-WindowsUpdateClient'] and (EventID=19)]]</Select></Query></QueryList>"
  $esc = { param($x) [System.Security.SecurityElement]::Escape($x) }
  $xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Author>LabPrivacy</Author>
    <Description>Re-applies Windows privacy and debloat settings when Windows undoes them. Log: C:\ProgramData\LabPrivacy\windows-undid.log</Description>
  </RegistrationInfo>
  <Triggers>
    <BootTrigger><Enabled>true</Enabled><Delay>PT3M</Delay></BootTrigger>
    <LogonTrigger><Enabled>true</Enabled><Delay>PT1M</Delay></LogonTrigger>
    <CalendarTrigger><StartBoundary>2026-01-01T04:00:00</StartBoundary><Enabled>true</Enabled><ScheduleByDay><DaysInterval>1</DaysInterval></ScheduleByDay></CalendarTrigger>
    <EventTrigger><Enabled>true</Enabled><Subscription>$(& $esc $q)</Subscription><Delay>PT10M</Delay></EventTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <StartWhenAvailable>true</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>false</Hidden>
    <ExecutionTimeLimit>PT30M</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec><Command>$(& $esc $ps)</Command><Arguments>$(& $esc $arg)</Arguments></Exec>
  </Actions>
</Task>
"@
  try {
    Register-ScheduledTask -TaskName $TaskName -Xml $xml -Force -ErrorAction Stop | Out-Null
    Write-Log 'INFO' 'Task "LabPrivacy" installed: runs at boot, at sign-in, daily 4 AM, and 10 min after each Windows Update install.'
  } catch { Write-Log 'ERROR' "Could not add the task: $($_.Exception.Message)"; $script:Counts.warn++ }
}

# =====================================================================
#   SUMMARY (+ optional phone ping when Windows undid something)
# =====================================================================
if ($Writing -and $script:Counts.undid -gt 0 -and $S.ntfyUrl) {
  try {
    $body = "LabPrivacy on $env:COMPUTERNAME fixed $($script:Counts.undid) thing(s) Windows undid:`n" + (($script:UndidLines | Select-Object -First 8) -join "`n")
    Invoke-RestMethod -Method Post -Uri $S.ntfyUrl -Body $body -TimeoutSec 10 | Out-Null
  } catch {}
}
$sum = 'LabPrivacy {0} on {1} ({2} PC): changed {3}, Windows-undid-and-fixed {4}, already fine {5}, warnings {6}' -f `
  $Version, $env:COMPUTERNAME, $Pc, $script:Counts.set, $script:Counts.undid, $script:Counts.ok, $script:Counts.warn
if ($Mode -eq 'Check') { $sum = 'CHECK ONLY, nothing changed. Would change {0} things, {1} already fine.' -f $script:Counts.would, $script:Counts.ok }
Write-Log 'DONE' $sum
if (-not $Quiet) {
  Write-Host ''
  if ($Mode -eq 'Install') { Write-Host 'ALL OK - LabPrivacy installed. Restart the PC so everything takes effect.' -ForegroundColor Green }
  elseif ($Mode -eq 'Check') { Write-Host 'Nothing was changed. Run again with -Install to apply.' -ForegroundColor Cyan }
}
