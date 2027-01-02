param([string]$Class, [switch]$Check, [switch]$Teardown)
$KitName = '01-kit'
$KitBaseUrl = 'https://dylan-howard.github.io/impact-public/chsm/v2/unit-11'
$ExpectedHash = 'b5ace1ce03c94a0bc1b3128f4d8d4c6a769a961a4343bbb18656c90ecfb6ec44'
$RequiresElevation = $false
$ErrorActionPreference = 'Stop'
function Assert-Platform([bool]$Elevated) {
    if ($PSVersionTable.PSEdition -ne 'Desktop' -or $PSVersionTable.PSVersion.Major -ne 5 -or $PSVersionTable.PSVersion.Minor -ne 1 -or -not [Environment]::Is64BitProcess) { throw 'Requires 64-bit Windows PowerShell 5.1.' }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $admin = (New-Object Security.Principal.WindowsPrincipal($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($admin -ne $Elevated) { throw 'Open PowerShell with the required elevation for this kit.' }
}
function Assert-NoReparse([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force
    if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unsafe directory: $Path" }
}
function Get-RawAcl([string]$Path) {
    $acl = (New-Object IO.DirectoryInfo($Path)).GetAccessControl([Security.AccessControl.AccessControlSections]'Access,Owner')
    $bytes = $acl.GetSecurityDescriptorBinaryForm()
    return New-Object Security.AccessControl.RawSecurityDescriptor($bytes, 0)
}
function Assert-TrustedParent([string]$Path, [bool]$VolumeRoot) {
    Assert-NoReparse $Path
    $raw = Get-RawAcl $Path
    $trusted = @('S-1-5-18','S-1-5-32-544','S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    if ($raw.Owner.Value -notin $trusted -or $null -eq $raw.DiscretionaryAcl) { throw "Unsafe owner or missing DACL: $Path" }
    $mask = if ($VolumeRoot) { [Convert]::ToUInt32('500D0140',16) } else { [Convert]::ToUInt32('500D0156',16) }
    foreach ($ace in $raw.DiscretionaryAcl) {
        if ($ace -isnot [Security.AccessControl.CommonAce]) { throw "Unsupported ACL: $Path" }
        if ($ace.AceFlags -band [Security.AccessControl.AceFlags]::InheritOnly) { continue }
        if ($ace.AceQualifier -eq [Security.AccessControl.AceQualifier]::AccessDenied) { continue }
        if ($ace.AceQualifier -ne [Security.AccessControl.AceQualifier]::AccessAllowed) { throw "Unsupported ACE: $Path" }
        $bits = [BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$ace.AccessMask),0)
        if ($ace.SecurityIdentifier.Value -notin $trusted -and ($bits -band $mask)) { throw "Untrusted write access: $Path" }
    }
}
function New-KitWorkspace([bool]$Elevated) {
    if ($Elevated) {
        $parent = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
        if (-not [IO.Path]::IsPathRooted($parent) -or $parent.StartsWith('\\')) { throw 'Program Files is not a local absolute path.' }
        $root = [IO.Path]::GetPathRoot($parent)
        if ([IO.Path]::GetDirectoryName($parent.TrimEnd('\')).TrimEnd('\') -ne $root.TrimEnd('\')) { throw 'Unexpected Program Files path.' }
        $drive = New-Object IO.DriveInfo($root)
        if ($drive.DriveType -ne [IO.DriveType]::Fixed -or $drive.DriveFormat -ne 'NTFS') { throw 'Program Files must be on a fixed NTFS volume.' }
        Assert-TrustedParent $root $true
        Assert-TrustedParent $parent $false
        $sddl = 'O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)'
    } else {
        $parent = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
        Assert-NoReparse $parent
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $sddl = "O:${sid}D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;$sid)"
    }
    $work = [IO.Path]::Combine($parent, ('ImpactKit-' + [Guid]::NewGuid().ToString('N')))
    if (Test-Path -LiteralPath $work) { throw 'Scratch path already exists.' }
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetSecurityDescriptorSddlForm($sddl)
    [void][IO.Directory]::CreateDirectory($work, $acl)
    Assert-NoReparse $work
    $raw = Get-RawAcl $work
    $owner = if ($Elevated) { 'S-1-5-32-544' } else { $sid }
    $principals = if ($Elevated) { @('S-1-5-18','S-1-5-32-544') } else { @('S-1-5-18',$sid) }
    if ($raw.Owner.Value -ne $owner -or -not ($raw.ControlFlags -band [Security.AccessControl.ControlFlags]::DiscretionaryAclProtected) -or $null -eq $raw.DiscretionaryAcl -or $raw.DiscretionaryAcl.Count -ne 2) { throw 'Scratch ACL is unsafe.' }
    foreach ($ace in $raw.DiscretionaryAcl) {
        if ($ace -isnot [Security.AccessControl.CommonAce] -or $ace.AceQualifier -ne [Security.AccessControl.AceQualifier]::AccessAllowed -or $ace.SecurityIdentifier.Value -notin $principals -or $ace.AccessMask -ne 2032127 -or [int]$ace.AceFlags -ne 3) { throw 'Scratch ACL is unsafe.' }
    }
    if (@($raw.DiscretionaryAcl | ForEach-Object { $_.SecurityIdentifier.Value } | Select-Object -Unique).Count -ne 2) { throw 'Scratch ACL is unsafe.' }
    return $work
}
function Remove-KitWorkspace([string]$Path) { if ($Path) { Remove-Item -LiteralPath $Path -Recurse -Force } }
function Invoke-KitDownload([string]$Url, [string]$Destination) {
    & ([IO.Path]::Combine([Environment]::SystemDirectory,'curl.exe')) -q --fail --silent --show-error --proto '=https' --output $Destination $Url
    if ($LASTEXITCODE -ne 0) { throw 'Download failed.' }
}
function Test-KitDigest([string]$Path, [string]$Expected) {
    $sha = [Security.Cryptography.SHA256]::Create()
    $stream = [IO.File]::OpenRead($Path)
    try { $actual = ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace('-','').ToLowerInvariant() }
    finally { $stream.Dispose(); $sha.Dispose() }
    return $actual -ceq $Expected.ToLowerInvariant()
}
function Expand-KitArchive([string]$Archive, [string]$Destination) {
    & ([IO.Path]::Combine([Environment]::SystemDirectory,'tar.exe')) -xzf $Archive -C $Destination
    if ($LASTEXITCODE -ne 0) { throw 'Archive extraction failed.' }
}
function Invoke-KitChild([string]$Script, [string[]]$ChildArguments) {
    $ps = [IO.Path]::Combine([Environment]::SystemDirectory,'WindowsPowerShell\v1.0\powershell.exe')
    & $ps -NoProfile -ExecutionPolicy Bypass -File $Script @ChildArguments
    if ($LASTEXITCODE -ne 0) { throw "Kit step failed: $([IO.Path]::GetFileName($Script))." }
}
function Read-KitConfirmation { Read-Host 'This removes the Unit 11 folders of EVERY class on this account. Type teardown to continue' }
function Invoke-Kit {
    param([bool]$CheckOnly, [bool]$TeardownOnly, [string]$Code)
    if ($CheckOnly -and $TeardownOnly) { throw '-Check and -Teardown cannot be combined.' }
    if ($TeardownOnly -and $Code) { throw "-Teardown removes every class's folders. Run it without -Class." }
    if ($ExpectedHash -notmatch '^[a-fA-F0-9]{64}$') { throw 'This source is not published. Fetch the published bootstrap from the kit URL.' }
    if (-not $TeardownOnly -and $Code -notmatch '^c[1-9]$') { throw 'Give the class code: & $kit -Class c1 (c1 to c9).' }
    Assert-Platform $RequiresElevation
    if ($TeardownOnly -and (Read-KitConfirmation) -cne 'teardown') { throw 'Not confirmed; nothing removed.' }
    $work = $null
    try {
        $work = New-KitWorkspace $RequiresElevation
        Push-Location -LiteralPath $work
        try {
            $archive = [IO.Path]::Combine($work, $KitName + '.tar.gz')
            Invoke-KitDownload ($KitBaseUrl + '/' + $KitName + '.tar.gz') $archive
            if (-not (Test-KitDigest $archive $ExpectedHash)) { throw 'Archive SHA-256 mismatch.' }
            Expand-KitArchive $archive $work
            $files = [IO.Path]::Combine($work, $KitName, 'files')
            if ($TeardownOnly) {
                Invoke-KitChild ([IO.Path]::Combine($files,'Reset-PayrollLab.ps1')) @()
            } else {
                if (-not $CheckOnly) { Invoke-KitChild ([IO.Path]::Combine($files,'Plant-PayrollLab.ps1')) @('-Class', $Code) }
                Invoke-KitChild ([IO.Path]::Combine($files,'Check-Kit.ps1')) @('-Class', $Code)
            }
        } finally { Pop-Location }
    } finally { if ($work) { Remove-KitWorkspace $work } }
    Write-Output "PASS: $KitName finished."
}
if ($MyInvocation.InvocationName -ne '.') {
    try { if ($args.Count -gt 0 -or ($Class -and $Class -notmatch '^c[1-9]$')) { throw 'Unknown arguments. A class code is c1 to c9.' }; Invoke-Kit ([bool]$Check) ([bool]$Teardown) $Class; exit 0 }
    catch { Write-Output "FAIL: $($_.Exception.Message)"; exit 1 }
}
