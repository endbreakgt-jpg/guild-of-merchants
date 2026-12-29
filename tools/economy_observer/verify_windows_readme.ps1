# Exercise the fenced O-1b examples on Linux PowerShell with a fake C: drive.
# External programs are replaced by argument-checking fixtures.
$ErrorActionPreference = 'Stop'
$readme = Get-Content -Raw -Encoding UTF8 (Join-Path $PSScriptRoot 'README.md')
$section = ($readme -split '### Linuxと商機・複数run', 2)[0]
$blocks = [regex]::Matches($section, '(?ms)^~~~powershell\r?\n(.*?)^~~~[ \t]*\r?$')
if ($blocks.Count -ne 3 -or [OperatingSystem]::IsWindows()) {
    throw 'Expected the three O-1b examples and an unused C: drive'
}

function Verify-Equal($actual, $expected) {
    if ($actual -cne $expected) { throw "Expected '$expected', got '$actual'" }
}

function git {
    Verify-Equal ($args -join '|') "-C|$repoPath|rev-parse|HEAD"
    $global:LASTEXITCODE = 0
    '53895c518a3e2ca36bb3495a0d97a593fc5a02c7'
}

function Invoke-GodotFixture {
    Verify-Equal ((Get-Item -LiteralPath $args[0]).FullName) $godotPath
    Verify-Equal ($args[1..3] -join '|') "--headless|--path|$repoPath"
    if ($env:APPDATA -ne $env:XDG_DATA_HOME -or $env:APPDATA -eq $savedAppData) {
        throw 'The Godot invocation must use isolated data directories'
    }
    if ($args[4] -eq '--editor') {
        Verify-Equal $args[5] '--import'
    } else {
        Verify-Equal ($args[4..10] -join '|') '--script|res://others/tests/gom_c02c_d2c_order_run.gd|reorder_lot_v1|policy_default|30|core|continuous'
    }
    if ($args[4] -eq '--script') { Verify-Equal (Split-Path -Leaf $args[11]) $expectedRaw }
    $calls.Add('Godot')
    $global:LASTEXITCODE = 0
}

function py {
    Verify-Equal $args[0] '-3.12'
    Verify-Equal ((Get-Item -LiteralPath $args[1]).FullName) $observerPath
    Verify-Equal $args[2] 'import'
    Verify-Equal (Split-Path -Leaf $args[3]) $expectedRaw
    Verify-Equal (Split-Path -Leaf $args[4]) $expectedDb
    $calls.Add('import')
    $global:LASTEXITCODE = 0
}

function Invoke-LauncherFixture {
    Verify-Equal ((Get-Item -LiteralPath $args[0]).FullName) $launcherPath
    Verify-Equal (Split-Path -Leaf $args[1]) $expectedDb
    $calls.Add('launch')
}

$fixture = Join-Path ([IO.Path]::GetTempPath()) ('gom-readme-check-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $fixture
$savedAppData = $env:APPDATA
$savedXdg = $env:XDG_DATA_HOME
try {
    $null = New-PSDrive -Name C -PSProvider FileSystem -Root $fixture
    $repoPath = Join-Path $fixture 'work/guild-of-merchants'
    $toolPath = Join-Path $repoPath 'tools/economy_observer'
    $godotPath = Join-Path $fixture 'Godot/Godot_v4.3-stable_win64_console.exe'
    $observerPath = Join-Path $toolPath 'observer.py'
    $launcherPath = Join-Path $toolPath 'launch_observer.bat'
    foreach ($path in @($godotPath, $observerPath, $launcherPath)) {
        $null = New-Item -ItemType File -Path $path -Force
    }
    for ($i = 0; $i -lt $blocks.Count; $i++) {
        $example = $blocks[$i].Groups[1].Value
        if ($i -eq 0 -and $example -notmatch '--script [^\r\n ]+ -- reorder_lot_v1') { throw 'Missing Godot argument separator' }
        $tokens = $null
        $parseErrors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($example, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors) { throw ($parseErrors | Out-String) }
        $calls = [Collections.Generic.List[string]]::new()
        $expectedRaw, $expectedDb = if ($i -eq 0) {
            'reorder-lot-30.jsonl', 'reorder-lot-30.sqlite'
        } else {
            '試験 1.jsonl', '試験 1.sqlite'
        }
        # Preserve the documented executable paths and argument expressions.
        $checked = $example.Replace('& $Godot ', 'Invoke-GodotFixture $Godot ').Replace('& $Launcher ', 'Invoke-LauncherFixture $Launcher ')
        Push-Location $(if ($i -eq 2) { $fixture } else { $repoPath })
        try { & ([scriptblock]::Create($checked)) } finally { Pop-Location }
        $expectedCalls = @('Godot,Godot,import,launch', 'import,launch', 'launch')
        Verify-Equal ($calls -join ',') $expectedCalls[$i]
        Verify-Equal $env:APPDATA $savedAppData
        Verify-Equal $env:XDG_DATA_HOME $savedXdg
    }
} finally {
    Remove-PSDrive -Name C -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $fixture -Recurse -Force
}
'README O-1b: 3 PowerShell examples passed with isolated paths and command fixtures'
