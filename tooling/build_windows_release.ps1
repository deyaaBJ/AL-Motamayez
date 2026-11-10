$ErrorActionPreference = "Stop"

$splitDebugInfo = "build\symbols\windows"
New-Item -ItemType Directory -Force $splitDebugInfo | Out-Null

flutter build windows --release `
  --obfuscate `
  --split-debug-info=$splitDebugInfo

$releaseDir = "build\windows\x64\runner\Release"
$bundleExe = Join-Path $releaseDir "motamayez.exe"
if (-not (Test-Path $bundleExe)) {
  throw "Windows release executable was not produced: $bundleExe"
}

$versionLine = Select-String -Path "pubspec.yaml" -Pattern '^version:\s*(\S+)' | Select-Object -First 1
if (-not $versionLine) {
  throw "Could not read application version from pubspec.yaml"
}
$version = $versionLine.Matches[0].Groups[1].Value.Split('+')[0]
$zipPath = "build\windows\motamayez-$version-windows.zip"
if (Test-Path $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
Compress-Archive -Path (Join-Path $releaseDir "*") -DestinationPath $zipPath -CompressionLevel Optimal
Write-Host "Release bundle created: $zipPath"
