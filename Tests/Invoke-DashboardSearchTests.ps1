#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
$root=Split-Path -Parent $PSScriptRoot
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'Start-dashboard.ps1'),[ref]$null,[ref]$null)
$script:count=0
function Assert-Test($Value,$Message){if(-not $Value){throw $Message};$script:count++}
$assignment=@($ast.EndBlock.Statements|Where-Object{$_ -is [Management.Automation.Language.AssignmentStatementAst] -and $_.Left.Extent.Text -match '\$xaml$'})[0]
. ([scriptblock]::Create($assignment.Extent.Text))
$window=[Windows.Markup.XamlReader]::Parse($xaml.OuterXml)
foreach($n in 'ResultsPanel','ResultsCard','ResultsTitle','SearchBox','StatusText','SearchButton','SearchProgress'){Set-Variable $n ($window.FindName($n))}
foreach($name in 'ConvertTo-DashboardLdapValue','Add-DashboardResultRow','Show-DashboardSearchResults','Start-DashboardSearch','Clear-DashboardSearch'){
 $fn=$ast.Find({param($x) $x -is [Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $name},$true); Assert-Test $fn "Missing $name"; . ([scriptblock]::Create($fn.Extent.Text))
}
function Stop-SupportToolsBackgroundRead { param($State) }
function Get-SupportToolsSession { $null }
$script:DashboardSearchState=@{Operation=$null}
$script:DashboardToolPaths=@{LAPS='x';ADTools='y'}
# LDAP filter values are escaped so a typed name can never change the query.
Assert-Test ((ConvertTo-DashboardLdapValue 'a*(b)\c') -eq 'a\2a\28b\29\5cc') 'LDAP special characters must be escaped.'
# Results: a computer, a locked user and the always-present LAPS (Entra) fallback.
Show-DashboardSearchResults -Query 'pc1' -Result ([pscustomobject]@{
 Computers=@([pscustomobject]@{Name='PC1';Os='Windows 11';Enabled=$true;Ou='A / B'})
 Users=@([pscustomobject]@{Sam='jdoe';Display='John Doe';Enabled=$true;Locked=$true;Mail='j@x.test';Department='IT';Ou='A'})})
Assert-Test ($ResultsPanel.Children.Count -eq 3) 'Two matches plus the LAPS fallback row are expected.'
Assert-Test ($ResultsTitle.Text -eq "2 match(es) for 'pc1'") 'Match count title.'
$actions=@($ResultsPanel.Children|ForEach-Object{$_.Child.Children[2].Children}|ForEach-Object{$_.Tag})
Assert-Test (@($actions|Where-Object{$_.Tool -eq 'LAPS' -and $_.Query -ceq 'PC1'}).Count -eq 1) 'A computer must offer LAPS for its own name.'
Assert-Test (@($actions|Where-Object{$_.Tool -eq 'ADTools' -and $_.Query -eq 'jdoe'}).Count -eq 1) 'A user must offer AD Tools for its sign-in name.'
Assert-Test (@($actions|Where-Object{$_.Tool -eq 'LAPS' -and $_.Query -ceq 'pc1'}).Count -eq 1) 'The fallback must search the typed text in LAPS (Entra-only devices).'
Show-DashboardSearchResults -Query 'zzz' -Result $null
Assert-Test ($ResultsTitle.Text -eq "No directory match for 'zzz'." -and $ResultsPanel.Children.Count -eq 1) 'No match must still offer the LAPS fallback.'
# Not signed in: the search still opens LAPS, and says why the directory was not searched.
$SearchBox.Text='ab'
Start-DashboardSearch
Assert-Test ($ResultsCard.Visibility -eq 'Visible' -and $ResultsTitle.Text -like 'Sign in to an AD environment*' -and $ResultsPanel.Children.Count -eq 1) 'Without a session only the LAPS route is offered.'
$SearchBox.Text='a'; Start-DashboardSearch
Assert-Test ($StatusText.Text -like 'Type at least two*') 'One character must not start a search.'
Clear-DashboardSearch
Assert-Test ($ResultsCard.Visibility -eq 'Collapsed' -and $SearchBox.Text -eq '') 'Clear must reset the search.'
# The tools read the pre-filled name once.
foreach($tool in 'ADTools\ADTools_GUI.ps1','LAPSLookup\LAPSLookup_GUI.ps1'){
 $text=Get-Content (Join-Path $root $tool) -Raw
 Assert-Test ($text -match 'SUPPORTTOOLS_QUERY' -and $text -match 'Remove-Item Env:SUPPORTTOOLS_QUERY') "$tool must consume SUPPORTTOOLS_QUERY once."
}
"PASS: $script:count dashboard search assertions; LDAP escaping, result cards and actions, LAPS fallback, no-session and short-input behavior, tool pre-fill."
