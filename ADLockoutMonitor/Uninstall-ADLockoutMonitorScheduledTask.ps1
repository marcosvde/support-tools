[CmdletBinding(SupportsShouldProcess = $true)]
param()

Set-StrictMode -Version Latest
$TaskPath = '\EssilorLuxotticaTools\'
$TaskName = 'ADLockoutMonitor-Agent'
if ($PSCmdlet.ShouldProcess($TaskName, 'Remove AD Lockout Monitor Scheduled Task')) {
    Unregister-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -Confirm:$false -ErrorAction SilentlyContinue
}
