param([string]$Python = (Get-Command python -ErrorAction Stop).Source)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Directory = $PSScriptRoot
$Script = Join-Path $Directory 'usage_history.py'
$Output = Join-Path $Directory 'windows-usage.json'
$DeviceIDFile = Join-Path $Directory 'device-id.txt'
if (!(Test-Path -LiteralPath $DeviceIDFile)) {
    [IO.File]::WriteAllText($DeviceIDFile, [Guid]::NewGuid().ToString())
}
$DeviceID = [IO.File]::ReadAllText($DeviceIDFile).Trim()
# Verify the actual exporter before registering any recurring task.
& $Python $Script --output $Output --device-id $DeviceID --label Windows
if ($LASTEXITCODE -ne 0) { throw 'Initial CC Switch usage export failed' }
$Sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
function EscapeXml([string]$Value) { [Security.SecurityElement]::Escape($Value) }
$Arguments = '"'+$Script+'" --output "'+$Output+'" --device-id '+$DeviceID+' --label Windows --due'
$Start = (Get-Date -Day 15 -Hour 9 -Minute 0 -Second 0).ToString('yyyy-MM-ddTHH:mm:ss')+'+08:00'
$Months = '<January/><February/><March/><April/><May/><June/><July/><August/><September/><October/><November/><December/>'
$Xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
 <RegistrationInfo><Description>Export existing CC Switch usage counters for TTS, monthly on the 15th. Read-only source database.</Description></RegistrationInfo>
 <Triggers>
  <CalendarTrigger><StartBoundary>$Start</StartBoundary><Enabled>true</Enabled><ScheduleByMonth><DaysOfMonth><Day>15</Day></DaysOfMonth><Months>$Months</Months></ScheduleByMonth></CalendarTrigger>
  <LogonTrigger><Enabled>true</Enabled><UserId>$Sid</UserId><Delay>PT2M</Delay></LogonTrigger>
 </Triggers>
 <Principals><Principal id="Author"><UserId>$Sid</UserId><LogonType>InteractiveToken</LogonType><RunLevel>LeastPrivilege</RunLevel></Principal></Principals>
 <Settings><MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy><DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries><StopIfGoingOnBatteries>false</StopIfGoingOnBatteries><StartWhenAvailable>true</StartWhenAvailable><ExecutionTimeLimit>PT5M</ExecutionTimeLimit><Enabled>true</Enabled></Settings>
 <Actions Context="Author"><Exec><Command>$(EscapeXml $Python)</Command><Arguments>$(EscapeXml $Arguments)</Arguments><WorkingDirectory>$(EscapeXml $Directory)</WorkingDirectory></Exec></Actions>
</Task>
"@
$Service = New-Object -ComObject 'Schedule.Service'
$Service.Connect()
$Folder = $Service.GetFolder('\')
$Existing = @($Folder.GetTasks(0)) | Where-Object {$_.Name -eq 'TTS-UsageHistory-Export'}
if ($Existing -and $Existing.Xml -notmatch 'Export existing CC Switch usage counters for TTS') {
    throw 'Task name already belongs to another job; no task was overwritten'
}
$Task = $Folder.RegisterTask('TTS-UsageHistory-Export', $Xml, 6, $null, $null, 3, $null)
[ordered]@{task=$Task.Name;enabled=$Task.Enabled;nextRun=$Task.NextRunTime.ToString('s');python=$Python;directory=$Directory;deviceID=$DeviceID} | ConvertTo-Json -Compress
