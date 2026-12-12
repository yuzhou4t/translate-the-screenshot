@echo off
setlocal EnableExtensions DisableDelayedExpansion
rem Boot the matching, tested Windows release without installing system-wide tools.
rem For an editable checkout, see the source instructions in docs\WINDOWS.md.
set "TTS_SOURCE_DIR=%~dp0"
set "TTS_RELEASE=v0.3.0-windows.1"
set "TTS_ZIP=TTS-0.3.0-Windows-x64.zip"
set "TTS_SHA256=04dae2b4f761ec8a797411abe2b5b3cb3f0a85e307e85023861bae7d9fec9193"
set "TTS_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%TTS_PS%" goto :missing
"%TTS_PS%" -NoLogo -NoProfile -NonInteractive -Command ^
 "$ErrorActionPreference='Stop'; $ProgressPreference='SilentlyContinue';" ^
 "Import-Module ($PSHOME+'\Modules\Microsoft.PowerShell.Management') -ErrorAction Stop;" ^
 "Import-Module ($PSHOME+'\Modules\Microsoft.PowerShell.Utility') -ErrorAction Stop;" ^
 "if (-not [Environment]::Is64BitOperatingSystem) { throw '64-bit Windows is required.' };" ^
 "$root=Join-Path $env:LOCALAPPDATA 'TTS\Releases';" ^
 "$cache=Join-Path $root ($env:TTS_RELEASE+'-'+$env:TTS_SHA256.Substring(0,12));" ^
 "$app=Join-Path $cache 'TTS.exe';" ^
 "if (-not (Test-Path -LiteralPath $app -PathType Leaf)) {" ^
 " $stage=Join-Path $root ([Guid]::NewGuid().ToString('N'));" ^
 " $null=[IO.Directory]::CreateDirectory($stage);" ^
 " try {" ^
 "  $zip=Join-Path $env:TTS_SOURCE_DIR $env:TTS_ZIP;" ^
 "  if (-not (Test-Path -LiteralPath $zip -PathType Leaf)) {" ^
 "   $zip=Join-Path $stage $env:TTS_ZIP;" ^
 "   $url='https://github.com/yuzhou4t/translate-the-screenshot/releases/download/'+$env:TTS_RELEASE+'/'+$env:TTS_ZIP;" ^
 "   [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12;" ^
 "   Write-Host ('Downloading the Windows runtime from '+$url);" ^
 "   Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $zip -TimeoutSec 600;" ^
 "  };" ^
 "  Write-Host 'Verifying SHA-256...';" ^
 "  $hash=[Security.Cryptography.SHA256]::Create();" ^
 "  try { $stream=[IO.File]::OpenRead($zip);" ^
 "   try { $digest=[BitConverter]::ToString($hash.ComputeHash($stream)).Replace('-','') } finally { $stream.Dispose() }" ^
 "  } finally { $hash.Dispose() };" ^
 "  if ($digest -ne $env:TTS_SHA256) { throw 'Invalid TTS archive. Nothing was installed.' };" ^
 "  Add-Type -AssemblyName System.IO.Compression.FileSystem;" ^
 "  Write-Host 'Extracting TTS...';" ^
 "  [IO.Compression.ZipFile]::ExtractToDirectory($zip,$stage);" ^
 "  $expanded=Join-Path $stage 'TTS';" ^
 "  if (-not (Test-Path -LiteralPath (Join-Path $expanded 'runtime\pythonw.exe'))) { throw 'Incomplete archive.' };" ^
 "  [IO.Directory]::Move($expanded,$cache);" ^
 " } finally { if ([IO.Directory]::Exists($stage)) { [IO.Directory]::Delete($stage,$true) } };" ^
 "};" ^
 "if ($env:TTS_BOOTSTRAP_VERIFY -eq '1') {" ^
 " $p=Start-Process -FilePath $app -WorkingDirectory $cache -ArgumentList '--verify-installation' -PassThru -Wait; exit $p.ExitCode" ^
 "} else { Start-Process -FilePath $app -WorkingDirectory $cache }"
if errorlevel 1 goto :failed
exit /b 0
:missing
echo Windows PowerShell is unavailable.
:failed
echo Please download the TTS Windows x64 ZIP from this release and extract the entire folder:
echo https://github.com/yuzhou4t/translate-the-screenshot/releases/tag/%TTS_RELEASE%
if not defined TTS_BOOTSTRAP_VERIFY pause
exit /b 1
