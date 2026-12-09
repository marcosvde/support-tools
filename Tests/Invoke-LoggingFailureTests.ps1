#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Core\SupportTools.Logging.psm1') -Force
$fixture=Join-Path $root ('tmp\logging-'+[guid]::NewGuid().ToString('N'));$null=New-Item -ItemType Directory -Path $fixture
$count=0
function Assert-Test($Value,$Message){if(-not $Value){throw $Message};$script:count++}
try {
 $bad=Join-Path $fixture 'file-instead-of-directory';[IO.File]::WriteAllText($bad,'fixture')
 try{throw 'Original operation failed.'}catch{
  $original=$_
  Write-SupportToolsLog -Message $original.Exception.Message -Level Error -LogDirectory $bad -WarningVariable warnings
  Assert-Test ($original.Exception.Message -eq 'Original operation failed.') 'Secondary logging must preserve the operation failure.'
  Assert-Test (@($warnings).Count -eq 1) 'Logging failure must surface as a nonfatal warning.'
 }
 $logRoot=Join-Path $fixture 'logs';$null=New-Item -ItemType Directory -Path $logRoot
 $path=Join-Path $logRoot 'SupportTools.log';[IO.File]::WriteAllText($path,('x'*5MB))
 Write-SupportToolsLog -Message 'after rotation' -LogDirectory $logRoot
 Assert-Test ((Get-Item ($path+'.1')).Length -eq 5MB) 'Previous log must be retained at rotation.'
 Assert-Test ((Get-Content $path -Raw) -like '*after rotation*') 'Current log must remain usable.'
 [IO.File]::WriteAllText($path,('y'*5MB));Write-SupportToolsLog -Message 'second rotation' -LogDirectory $logRoot
 Assert-Test (@(Get-ChildItem $logRoot -File).Count -eq 2) 'Retention must keep only one previous log.'
 "PASS: $count logging assertions; original failure preserved, warning visible, bounded retention."
}finally{Remove-Item -LiteralPath $fixture -Recurse -Force}
