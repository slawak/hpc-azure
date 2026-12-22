# Operator only (PowerShell 7.4+). Check before any writes. Never change ACLs on
# an arbitrary directory supplied by a caller, even on a failed or partial run.
function Assert-McmPrivatePath {
    param([Parameter(Mandatory)][string]$Path,[switch]$Directory)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.PSProvider.Name -ne 'FileSystem' -or $item.PSIsContainer -ne $Directory.IsPresent -or
        ($Directory -and ($item.FullName -eq $item.Root.FullName -or $item.FullName -eq $HOME))) {
        throw 'Use a dedicated private operator path.'
    }
    $repo = [IO.Path]::GetFullPath("$PSScriptRoot/../..")
    for ($p = $item; $p; $p = $(if ($p -is [IO.DirectoryInfo]) { $p.Parent } else { $p.Directory })) {
        if ($p.FullName -eq $repo -or ($p.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Keep operator data outside the repository and avoid redirected paths.'
        }
    }
    if ($IsWindows) {
        $sid = [Security.Principal.SecurityIdentifier]
        $allowed = @([Security.Principal.WindowsIdentity]::GetCurrent().User.Value,'S-1-5-18','S-1-5-32-544')
        $acl = Get-Acl -LiteralPath $item.FullName
        if ($acl.GetOwner($sid).Value -notin $allowed) { throw 'Unexpected owner of operator data.' }
        foreach ($rule in $acl.GetAccessRules($true,$true,$sid)) {
            if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $allowed) {
                throw 'Restrict operator data to the operator, SYSTEM and local administrators.'
            }
        }
    } elseif ([int][IO.File]::GetUnixFileMode($item.FullName) -band 63) {
        throw 'Restrict operator data to the owner (0700 directories, 0600 files).'
    }
    $item.FullName
}
