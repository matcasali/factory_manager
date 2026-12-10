# Runs the integration test on Cobalt, the Lua VM bundled in CC:Tweaked.
# Usage:  .\tests\run.ps1 -Jar "<path to cc-tweaked-1.21.1-forge-1.120.2.jar>" [-Verbose]
param(
  [Parameter(Mandatory = $true)][string]$Jar,
  [switch]$VerboseLog
)
$ErrorActionPreference = "Stop"
$tests = $PSScriptRoot
$root = Split-Path $tests -Parent
$work = Join-Path $tests ".work"
$out = Join-Path $tests "out"
New-Item -ItemType Directory -Force $work, $out | Out-Null

Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path $Jar))
try {
  foreach ($e in $zip.Entries) {
    $name = $e.FullName
    if ($name -like "META-INF/jarjar/cobalt-*.jar") {
      [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, (Join-Path $work "cobalt.jar"), $true)
    } elseif ($name -like "data/computercraft/lua/*" -and $e.Name -ne "") {
      $dest = Join-Path $work $name
      New-Item -ItemType Directory -Force (Split-Path $dest -Parent) | Out-Null
      [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $dest, $true)
    }
  }
} finally { $zip.Dispose() }

$cobalt = Join-Path $work "cobalt.jar"
& javac -d $work -cp $cobalt (Join-Path $tests "Run.java")
if ($LASTEXITCODE -ne 0) { throw "javac failed" }

Push-Location (Join-Path $work "data/computercraft/lua")
try {
  $v = if ($VerboseLog) { "-v" } else { "" }
  & python (Join-Path $root "tools/bundle.py")
  foreach ($t in @("test.lua", "test_bundle.lua")) {
    Write-Host "### $t"
    & java -cp "$cobalt;$work" Run (Join-Path $tests $t) (Join-Path $root "src") $out $tests $v
  }
} finally { Pop-Location }
