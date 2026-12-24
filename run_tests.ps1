Set-Location $PSScriptRoot
$tests = Get-ChildItem tests\*.lua
$failed = 0
# Test this checkout's sources rather than the installed package.
$previousInit = $env:LUA_INIT
$env:LUA_INIT = '@tests/support/use_sources.lua'
foreach ($f in $tests) {
  Write-Host "=== $($f.Name) ==="
  & .\lua.bat $f.FullName
  if ($LASTEXITCODE -ne 0) { $failed++ }
}
$env:LUA_INIT = $previousInit
if ($failed -gt 0) {
  Write-Host "`n$failed test file(s) FAILED" -ForegroundColor Red
  exit 1
} else {
  Write-Host "`nAll test files passed" -ForegroundColor Green
}
