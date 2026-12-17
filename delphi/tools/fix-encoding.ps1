<#
.SYNOPSIS
  Normalise source-file encodings and line endings for the Freefall Delphi tree.

.DESCRIPTION
  Convention (see delphi/README.md):
    .pas .dpr .sql .md   -> UTF-8 with BOM, CRLF
    .cmd .ps1 .psm1      -> ASCII, no BOM, CRLF
    .inc                 -> ASCII, no BOM, CRLF
  Reads each file, normalises every newline to CRLF, and rewrites it with the
  right byte-order mark. Safe to re-run.

.PARAMETER Root
  Directory to walk (default: the delphi/ folder that contains tools/).

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\fix-encoding.ps1
#>
[CmdletBinding()]
param(
  [string]$Root = ''
)

if (-not $Root) {
  $Root = Split-Path -Parent $PSScriptRoot
}
if (-not (Test-Path $Root)) {
  throw "Root not found: $Root"
}

$utf8Bom   = New-Object System.Text.UTF8Encoding($true)
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

$bomExtensions   = @('.pas', '.dpr', '.sql', '.md')
$noBomExtensions = @('.cmd', '.ps1', '.psm1', '.inc')

$changed = 0
$scanned = 0

foreach ($file in (Get-ChildItem -Path $Root -Recurse -File)) {
  $ext = $file.Extension.ToLowerInvariant()
  if ($ext -notin ($bomExtensions + $noBomExtensions)) { continue }
  $scanned++

  $text = [System.IO.File]::ReadAllText($file.FullName)
  # Collapse every newline style to CRLF.
  $normalised = $text -replace "`r`n", "`n"
  $normalised = $normalised -replace "`r", "`n"
  $normalised = $normalised -replace "`n", "`r`n"

  $encoding = if ($bomExtensions -contains $ext) { $utf8Bom } else { $utf8NoBom }
  [System.IO.File]::WriteAllText($file.FullName, $normalised, $encoding)
  $changed++
}

Write-Output ("fix-encoding: scanned {0} files, rewrote {1}" -f $scanned, $changed)