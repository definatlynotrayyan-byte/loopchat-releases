param(
    [Parameter(Mandatory=$true)][string]$Archive,
    [Parameter(Mandatory=$true)][string]$InstallDirectory,
    [int]$WaitForProcessId = 0,
    [string]$ReadyFile,
    [switch]$NoLaunch,
    [switch]$ValidateOnly
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
# Cloud Files placeholders are reparse points too; they do not redirect names.
# Inspect the native tag rather than treating every OneDrive folder as a link.
# https://learn.microsoft.com/en-us/windows/win32/fileio/reparse-point-tags
if (!('LoopChat.UpdatePaths' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace LoopChat {
    public static class UpdatePaths {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct FindData {
            public uint Attributes;
            public System.Runtime.InteropServices.ComTypes.FILETIME Creation, Access, Write;
            public uint SizeHigh, SizeLow, Tag, Reserved;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string Name;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string Alternate;
        }
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern IntPtr FindFirstFileW(string path, out FindData data);
        [DllImport("kernel32.dll")] static extern bool FindClose(IntPtr handle);
        public static uint Tag(string path) {
            FindData data;
            var handle = FindFirstFileW(path, out data);
            if (handle == new IntPtr(-1)) throw new Win32Exception(Marshal.GetLastWin32Error());
            try { return data.Tag; } finally { FindClose(handle); }
        }
        public static bool IsCloud(uint tag) { return (tag & 0xffff0fffU) == 0x9000001aU; }
    }
}
'@
}
function Assert-LocalPath([string]$path) {
    $item = Get-Item -LiteralPath $path -Force
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -and
        ![LoopChat.UpdatePaths]::IsCloud([LoopChat.UpdatePaths]::Tag($item.FullName))) {
        throw 'App folder contains a junction, symbolic link or unsupported reparse point.'
    }
}
function Assert-LocalAppTree([string]$path) {
    # Check ancestors as well as children, without traversing a directory link.
    $ancestor = $path
    while ($ancestor) {
        Assert-LocalPath $ancestor
        $ancestor = Split-Path $ancestor -Parent
    }
    $pending = New-Object 'Collections.Generic.Stack[string]'
    $pending.Push($path)
    while ($pending.Count) {
        $folder = $pending.Pop()
        Assert-LocalPath $folder
        foreach ($item in Get-ChildItem -LiteralPath $folder -Force) {
            Assert-LocalPath $item.FullName
            if ($item.PSIsContainer) { $pending.Push($item.FullName) }
        }
    }
}
function Write-Status([string]$status, [string]$message) {
    if ($ReadyFile) { [IO.File]::WriteAllText($ReadyFile, (@{status=$status; message=$message} | ConvertTo-Json -Compress)) }
}
$stage = $null
$backup = $null
try {
    $Archive = (Resolve-Path -LiteralPath $Archive).Path
    $InstallDirectory = (Resolve-Path -LiteralPath $InstallDirectory).Path.TrimEnd('\')
    $target = Get-Item -LiteralPath $InstallDirectory
    if (!$target.PSIsContainer) { throw 'Update destination must be a regular app folder.' }
    Assert-LocalAppTree $InstallDirectory
    if (!(Test-Path -LiteralPath (Join-Path $InstallDirectory 'loopchat.exe'))) { throw 'Destination does not contain LoopChat.' }
    $rsa = New-Object Security.Cryptography.RSACryptoServiceProvider
    $rsa.PersistKeyInCsp = $false
    try {
        $rsa.FromXmlString([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'windows-update-public.xml')))
        $raw = [IO.File]::ReadAllBytes(($Archive + '.update.json'))
        if ($raw.Length -gt 4096) { throw 'Update manifest is too large.' }
        if ((Get-Item -LiteralPath ($Archive + '.update.json.sig')).Length -gt 1024) { throw 'Update signature is too large.' }
        $sig = [Convert]::FromBase64String([IO.File]::ReadAllText(($Archive + '.update.json.sig')))
        if (!$rsa.VerifyData($raw, 'SHA256', $sig)) { throw 'Update signature is invalid.' }
    } finally { $rsa.Dispose() }
    $manifest = [Text.Encoding]::UTF8.GetString($raw) | ConvertFrom-Json
    if ($manifest.product -ne 'LoopChat' -or $manifest.version -notmatch '^\d{1,3}\.\d{1,3}\.\d{1,3}(-dev\.\d{1,4})?$' -or !($manifest.build -is [int] -or $manifest.build -is [long]) -or $manifest.build -lt 1 -or $manifest.file -cne [IO.Path]::GetFileName($Archive) -or $manifest.bytes -ne (Get-Item -LiteralPath $Archive).Length -or $manifest.sha256 -cne (Get-FileHash -LiteralPath $Archive -Algorithm SHA256).Hash.ToLowerInvariant()) { throw 'Update package does not match its signed manifest.' }
    $installed = [Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $InstallDirectory 'loopchat.exe'))
    $installedName = $installed.ProductVersion.Split('+')[0]
    if ($installedName -notmatch '^\d{1,3}\.\d{1,3}\.\d{1,3}(-dev\.\d{1,4})?$') { throw 'Installed version is not recognized.' }
    if ([version]$manifest.version.Split('-')[0] -lt [version]$installedName.Split('-')[0] -or $manifest.build -le $installed.FilePrivatePart) { throw 'Update is not newer than the installed version.' }
    $parent = Split-Path $InstallDirectory -Parent
    $stage = Join-Path $parent ('.loopchat-stage-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stage | Out-Null
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        # OpenRead holds a read-only file handle. Recheck after locking so a
        # package replacement between the first hash and extraction is rejected.
        if ($manifest.sha256 -cne (Get-FileHash -LiteralPath $Archive -Algorithm SHA256).Hash.ToLowerInvariant()) { throw 'Update changed before extraction.' }
        $total = 0L
        $seen = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($entry in $zip.Entries) {
            $name = $entry.FullName.Replace('\','/')
            if ($name.Contains(':') -or $name.StartsWith('/') -or $name -match '(^|/)\.\.?(/|$)' -or $name -match '(^|/)[^/]*[. ](/|$)' -or $name -match '[\x00-\x1f]' -or !$seen.Add($name)) { throw 'Unsafe or duplicate archive entry.' }
            if (!($name -eq 'loopchat.exe' -or $name -match '^[A-Za-z0-9_.-]+\.dll$' -or $name -in @('README.md','native_assets.json','Apply-WindowsUpdate.ps1','windows-update-public.xml') -or $name.StartsWith('data/'))) { throw 'Unexpected file in update package.' }
            $total += $entry.Length
            if ($total -gt 256MB) { throw 'Expanded update exceeds size limit.' }
            $dest = [IO.Path]::GetFullPath((Join-Path $stage $name))
            if (!$dest.StartsWith(($stage + '\'), [StringComparison]::OrdinalIgnoreCase)) { throw 'Archive entry escapes staging folder.' }
            if ($name.EndsWith('/')) { New-Item -ItemType Directory -Path $dest -Force | Out-Null; continue }
            New-Item -ItemType Directory -Path (Split-Path $dest) -Force | Out-Null
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dest, $false)
        }
    } finally { $zip.Dispose() }
    foreach ($required in @('loopchat.exe','flutter_windows.dll','data\app.so')) {
        if (!(Test-Path -LiteralPath (Join-Path $stage $required))) { throw ('Missing update file: ' + $required) }
    }
    $stagedVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $stage 'loopchat.exe'))
    if ($stagedVersion.ProductVersion.Split('+')[0] -ne $manifest.version -or $stagedVersion.FilePrivatePart -ne $manifest.build) { throw 'Binary version does not match signed manifest.' }
    if ($ValidateOnly) { Write-Output 'Signature, checksum, version and archive validation passed.'; return }
    if ($WaitForProcessId -gt 0) {
        $running = Get-Process -Id $WaitForProcessId -ErrorAction SilentlyContinue
        if ($running -and $running.Path -ne (Join-Path $InstallDirectory 'loopchat.exe')) { throw 'Unexpected process requested for update.' }
        Write-Status 'ready' 'Update verified. Waiting for LoopChat to close.'
        if ($running -and !$running.WaitForExit(60000)) { throw 'LoopChat did not close; app was not replaced.' }
    }
    foreach ($running in Get-Process -Name loopchat -ErrorAction SilentlyContinue) {
        if ($running.Path -eq (Join-Path $InstallDirectory 'loopchat.exe')) { throw 'Close LoopChat before updating.' }
    }
    # Replace binaries only. Never access AppData, the encrypted vault or OS key storage.
    Assert-LocalAppTree $InstallDirectory
    $backup = Join-Path $parent ('.loopchat-previous-' + [guid]::NewGuid().ToString('N'))
    Move-Item -LiteralPath $InstallDirectory -Destination $backup
    try { Move-Item -LiteralPath $stage -Destination $InstallDirectory; $stage = $null }
    catch { Move-Item -LiteralPath $backup -Destination $InstallDirectory; $backup = $null; throw }
    Write-Status 'complete' 'Updated application files; account storage was retained.'
    # The GUI parent exits after the ready handshake, closing its output pipes.
    # Persist status instead of writing to a pipe after its reader has exited.
    if (!$ReadyFile) { Write-Output ('Updated LoopChat to ' + $manifest.version + '. Previous binaries retained at ' + $backup) }
    if (!$NoLaunch) { Start-Process -FilePath (Join-Path $InstallDirectory 'loopchat.exe') -WorkingDirectory $InstallDirectory -WindowStyle Normal | Out-Null }
} catch { Write-Status 'error' $_.Exception.Message; throw }
finally {
    # A staging folder is ours only after its absolute path was verified above.
    if ($stage -and (Test-Path -LiteralPath $stage)) {
        $checked = [IO.Path]::GetFullPath($stage)
        if ((Split-Path $checked -Parent) -eq $parent -and (Split-Path $checked -Leaf) -match '^\.loopchat-stage-[a-f0-9]{32}$') { Remove-Item -LiteralPath $checked -Recurse -Force }
    }
}
