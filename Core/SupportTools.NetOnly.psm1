Set-StrictMode -Version 2.0
# Starts a process with network-only credentials (the same as "runas /netonly"): the process keeps the local Windows
# identity and uses the supplied domain account only for network authentication. This is how a computer that is not
# in the domain (for example a Full Entra ID computer on the VPN) can read Active Directory without any password being
# stored: the SecureString goes straight to Windows and is zeroed afterwards. Windows PowerShell 5.1 compatible.
# The technique follows the Senha AD tool, which has used it on Full Entra ID computers over the VPN.

$script:NetOnlyLoaded = $false

function Initialize-SupportToolsNetOnly {
    if ($script:NetOnlyLoaded -or ('SupportTools.NetOnlyNative' -as [type])) { $script:NetOnlyLoaded = $true; return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace SupportTools
{
    public static class NetOnlyNative
    {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct STARTUPINFO
        {
            public int cb; public string lpReserved; public string lpDesktop; public string lpTitle;
            public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
            public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
        }
        [StructLayout(LayoutKind.Sequential)]
        struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }

        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool CreateProcessWithLogonW(string user, string domain, IntPtr password, int logonFlags,
            string application, System.Text.StringBuilder commandLine, int creationFlags, IntPtr environment, string directory,
            ref STARTUPINFO startup, out PROCESS_INFORMATION info);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);

        public static int Start(string user, string domain, System.Security.SecureString password, string application, string commandLine, string directory)
        {
            STARTUPINFO si = new STARTUPINFO();
            si.cb = Marshal.SizeOf(typeof(STARTUPINFO));
            si.dwFlags = 0x1;      // STARTF_USESHOWWINDOW
            si.wShowWindow = 0;    // SW_HIDE
            PROCESS_INFORMATION pi;
            IntPtr secret = IntPtr.Zero;
            try
            {
                secret = Marshal.SecureStringToGlobalAllocUnicode(password);
                // LOGON_NETCREDENTIALS_ONLY = 2; CREATE_NEW_CONSOLE (hidden by SW_HIDE) | CREATE_UNICODE_ENVIRONMENT
                bool ok = CreateProcessWithLogonW(user, domain, secret, 2, application, new System.Text.StringBuilder(commandLine),
                    0x10 | 0x400, IntPtr.Zero, directory, ref si, out pi);
                if (!ok) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
                CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
                return pi.dwProcessId;
            }
            finally { if (secret != IntPtr.Zero) Marshal.ZeroFreeGlobalAllocUnicode(secret); }
        }
    }
}
'@
    $script:NetOnlyLoaded = $true
}

function Get-SupportToolsNetOnlyForms {
    # The ways Windows accepts the account name. On Full Entra ID computers Windows may refuse user+domain (error 1348)
    # or a null domain (1367) depending on the tenant, so several forms are tried; the first one that works is returned.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$UserName, [string]$Domain)
    $forms = New-Object System.Collections.Generic.List[object]
    if ($UserName -match '^([^\\]+)\\(.+)$') { $forms.Add(@{ Name = 'DomainUser'; User = $Matches[2]; Domain = $Matches[1] }); return $forms.ToArray() }
    if ($UserName -match '@') { $forms.Add(@{ Name = 'Upn'; User = $UserName; Domain = $null }); return $forms.ToArray() }
    if ($Domain -match '\.') { $forms.Add(@{ Name = 'ImplicitUpn'; User = "$UserName@$Domain"; Domain = $null }) }
    if ($Domain) { $forms.Add(@{ Name = 'Domain'; User = $UserName; Domain = $Domain }) }
    $forms.Add(@{ Name = 'NullDomain'; User = $UserName; Domain = $null })
    if ($Domain -match '\.') { $forms.Add(@{ Name = 'NetBios'; User = $UserName; Domain = ($Domain -split '\.')[0].ToUpperInvariant() }) }
    return $forms.ToArray()
}

function Start-SupportToolsNetOnlyProcess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscredential]$Credential,
        [Parameter(Mandatory)][string]$FilePath,
        [string]$Arguments = '',
        [string]$WorkingDirectory,
        [string]$Domain
    )
    Initialize-SupportToolsNetOnly
    if (-not $WorkingDirectory) { $WorkingDirectory = [Environment]::GetFolderPath('UserProfile') }
    $commandLine = ('"{0}" {1}' -f $FilePath, $Arguments).TrimEnd()
    $attempts = @()
    foreach ($form in @(Get-SupportToolsNetOnlyForms -UserName $Credential.UserName -Domain $Domain)) {
        try {
            $processId = [SupportTools.NetOnlyNative]::Start([string]$form.User, $form.Domain, $Credential.Password, $FilePath, $commandLine, $WorkingDirectory)
            return [pscustomobject]@{ ProcessId = $processId; Form = $form.Name }
        }
        catch {
            $base = $_.Exception.GetBaseException()
            $code = if ($base -is [System.ComponentModel.Win32Exception]) { $base.NativeErrorCode } else { 0 }
            $attempts += "$($form.Name)=$code"
            # Windows refused this way of naming the account: try the next one. Stop when the service itself is unavailable.
            if ($code -in 1058, 1068, 2, 0) { throw }
        }
    }
    throw "Windows refused every way of opening the network-only session ($($attempts -join ', '))."
}

Export-ModuleMember -Function Initialize-SupportToolsNetOnly, Get-SupportToolsNetOnlyForms, Start-SupportToolsNetOnlyProcess
