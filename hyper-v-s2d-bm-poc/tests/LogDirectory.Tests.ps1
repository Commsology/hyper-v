BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'hardening' 'HostHardening.ps1')
    function New-Rule([string]$Identity, [string]$Rights, [string]$Type = 'Allow') {
        [pscustomobject]@{ IdentityReference = $Identity; FileSystemRights = $Rights; AccessControlType = $Type }
    }
    $script:Good = @((New-Rule 'BUILTIN\Administrators' 'FullControl'), (New-Rule 'NT AUTHORITY\SYSTEM' 'FullControl'))
    $script:Plain = [System.IO.FileAttributes]::Directory
}

Describe 'Get-LogDirectoryProblems' {
    It 'accepts a folder owned by Administrators with Administrators and SYSTEM only' {
        Get-LogDirectoryProblems -Owner 'BUILTIN\Administrators' -Attributes $script:Plain -Rules $script:Good | Should -BeNullOrEmpty
    }

    It 'accepts SYSTEM as the owner' {
        Get-LogDirectoryProblems -Owner 'NT AUTHORITY\SYSTEM' -Attributes $script:Plain -Rules $script:Good | Should -BeNullOrEmpty
    }

    It 'refuses a folder owned by an ordinary user' {
        $p = @(Get-LogDirectoryProblems -Owner 'LAB\mallory' -Attributes $script:Plain -Rules $script:Good)
        $p.Count | Should -Be 1
        $p[0] | Should -BeLike '*owner*LAB\mallory*'
    }

    It 'refuses a reparse point' {
        $attr = [System.IO.FileAttributes]::Directory -bor [System.IO.FileAttributes]::ReparsePoint
        $p = @(Get-LogDirectoryProblems -Owner 'BUILTIN\Administrators' -Attributes $attr -Rules $script:Good)
        $p | Should -Not -BeNullOrEmpty
        $p[0] | Should -BeLike '*reparse point*'
    }

    It 'refuses another account that can write, by any write right' {
        foreach ($right in 'Write', 'Modify', 'FullControl', 'CreateFiles', 'AppendData', 'WriteData', 'Delete', 'DeleteSubdirectoriesAndFiles', 'ChangePermissions', 'TakeOwnership', 'ReadAndExecute, Write') {
            $rules = $script:Good + (New-Rule 'BUILTIN\Users' $right)
            $p = @(Get-LogDirectoryProblems -Owner 'BUILTIN\Administrators' -Attributes $script:Plain -Rules $rules)
            $p.Count | Should -Be 1 -Because "BUILTIN\Users with $right"
            $p[0] | Should -BeLike '*BUILTIN\Users*'
        }
    }

    It 'allows another account that can only read' {
        $rules = $script:Good + (New-Rule 'BUILTIN\Users' 'ReadAndExecute, Synchronize')
        Get-LogDirectoryProblems -Owner 'BUILTIN\Administrators' -Attributes $script:Plain -Rules $rules | Should -BeNullOrEmpty
    }

    It 'ignores a deny rule' {
        $rules = $script:Good + (New-Rule 'BUILTIN\Users' 'FullControl' 'Deny')
        Get-LogDirectoryProblems -Owner 'BUILTIN\Administrators' -Attributes $script:Plain -Rules $rules | Should -BeNullOrEmpty
    }

    It 'knows Administrators and SYSTEM by their security identifiers too' {
        $rules = @((New-Rule 'S-1-5-32-544' 'FullControl'), (New-Rule 'S-1-5-18' 'FullControl'))
        Get-LogDirectoryProblems -Owner 'S-1-5-32-544' -Attributes $script:Plain -Rules $rules | Should -BeNullOrEmpty
    }

    It 'reports every problem, not only the first' {
        $attr = [System.IO.FileAttributes]::Directory -bor [System.IO.FileAttributes]::ReparsePoint
        $rules = $script:Good + (New-Rule 'Everyone' 'Modify')
        @(Get-LogDirectoryProblems -Owner 'LAB\mallory' -Attributes $attr -Rules $rules).Count | Should -Be 3
    }
}

Describe 'Write-HardeningLog' {
    BeforeEach {
        $script:Dir = Join-Path ([System.IO.Path]::GetTempPath()) ("hh-log-{0}" -f [guid]::NewGuid())
        New-Item -ItemType Directory -Path $script:Dir | Out-Null
    }

    It 'writes the content to a new file' {
        $path = Join-Path $script:Dir 'a.json'
        Write-HardeningLog -Path $path -Content '{"x":1}'
        Get-Content -Raw $path | Should -Be '{"x":1}'
    }

    It 'refuses to overwrite a file that already exists' {
        $path = Join-Path $script:Dir 'a.json'
        Set-Content -Path $path -Value 'planted'
        { Write-HardeningLog -Path $path -Content 'new' } | Should -Throw
        (Get-Content -Raw $path).Trim() | Should -Be 'planted'
    }

    It 'gives each default log name a part that is unique to the run' {
        $a = New-HardeningLogName -Prefix 'harden-X'
        $b = New-HardeningLogName -Prefix 'harden-X'
        $a | Should -Not -Be $b
        $a | Should -Match '^harden-X-\d{8}-\d{6}-[0-9a-f]{8}\.json$'
    }
}
