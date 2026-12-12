param([string]$Destination = (Join-Path $PSScriptRoot '..\build\dashboard'))
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Version = '1.0.3537.50'
$Sha256 = '5ea526bbd728adda0da4d31219267e96460494a427e4894c4e09d9f320f4b9aa'
$Output = [IO.Path]::GetFullPath($Destination)
$Cache = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\build\WebView2-$Version"))
New-Item -ItemType Directory -Force -Path $Output,$Cache | Out-Null
$Archive = Join-Path $Cache 'webview2.zip'
if (!(Test-Path $Archive) -or (Get-FileHash $Archive).Hash -ne $Sha256) {
    Invoke-WebRequest "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/$Version/microsoft.web.webview2.$Version.nupkg" -OutFile $Archive -UseBasicParsing
}
if ((Get-FileHash $Archive).Hash -ne $Sha256) { throw 'WebView2 package hash mismatch.' }
Expand-Archive -Path $Archive -DestinationPath $Cache -Force
foreach ($File in 'Microsoft.Web.WebView2.Core.dll','Microsoft.Web.WebView2.WinForms.dll') {
    Copy-Item (Join-Path $Cache "lib\net462\$File") $Output -Force
}
Copy-Item (Join-Path $Cache 'runtimes\win-x64\native\WebView2Loader.dll') $Output -Force
Copy-Item (Join-Path $Cache 'LICENSE.txt') (Join-Path $Output 'WebView2-LICENSE.txt') -Force
Copy-Item (Join-Path $Cache 'NOTICE.txt') (Join-Path $Output 'WebView2-NOTICE.txt') -Force
$Compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
& $Compiler /nologo /target:exe /platform:x64 /codepage:65001 /optimize+ "/out:$Output\TTS-Dashboard.exe" "/r:$Output\Microsoft.Web.WebView2.Core.dll" "/r:$Output\Microsoft.Web.WebView2.WinForms.dll" /r:System.Windows.Forms.dll /r:System.Drawing.dll "/resource:$(Join-Path $PSScriptRoot 'native\History.js'),TTS.History.js" (Join-Path $PSScriptRoot 'native\Dashboard.cs')
if ($LASTEXITCODE) { throw 'Dashboard build failed.' }
