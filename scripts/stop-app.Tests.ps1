#Requires -Version 5.1

Describe 'stop-app.ps1' {
    BeforeAll {
        $script:stopScript = Join-Path -Path $PSScriptRoot -ChildPath 'stop-app.ps1'
    }

    It 'stops a process running from inside AppDir and releases file locks' {
        $tempRoot = Join-Path -Path $TestDrive -ChildPath 'scoop-stop-test'
        $appDir = Join-Path -Path $tempRoot -ChildPath 'apps\dummyapp'
        $verDir = Join-Path -Path $appDir -ChildPath '1.0.0'
        New-Item -ItemType Directory -Path $verDir -Force | Out-Null

        # Copy a tiny built-in console binary so its ExecutablePath is strictly inside $appDir.
        $sourceExe = Join-Path -Path $env:SystemRoot -ChildPath 'System32\ping.exe'
        $copiedExe = Join-Path -Path $verDir -ChildPath 'dummy-worker.exe'
        Copy-Item -LiteralPath $sourceExe -Destination $copiedExe -Force

        $proc = Start-Process -FilePath $copiedExe -ArgumentList @('127.0.0.1', '-n', '30') -WindowStyle Hidden -PassThru
        try {
            Start-Sleep -Milliseconds 300
            $proc.HasExited | Should -BeFalse

            & $script:stopScript -AppDir $appDir -AppName 'dummyapp' -GracefulTimeoutMs 500 -ForceTimeoutMs 5000

            $proc.Refresh()
            $proc.HasExited | Should -BeTrue

            # Verifies the executable and directory are unlocked (simulating Move-Item / Remove-Item).
            $renamedDir = Join-Path -Path $appDir -ChildPath '_1.0.0.old'
            { Move-Item -LiteralPath $verDir -Destination $renamedDir -ErrorAction Stop } | Should -Not -Throw
            Test-Path -LiteralPath $renamedDir | Should -BeTrue
        } finally {
            if ($proc -and -not $proc.HasExited) {
                Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'ignores non-existent AppDir and does not terminate unrelated processes' {
        $missingDir = Join-Path -Path $TestDrive -ChildPath 'does-not-exist'
        { & $script:stopScript -AppDir $missingDir -AppName 'missing' } | Should -Not -Throw

        $currentProc = Get-Process -Id $PID
        $currentProc.HasExited | Should -BeFalse
    }
}
