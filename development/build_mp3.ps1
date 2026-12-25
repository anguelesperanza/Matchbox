<#
	Builds matchbox/mp3/mp3.c into the libraries committed beside it, for Windows and Android. Run it after editing mp3.c, or to take
	the decoder of a newer Odin. The consoles compile mp3.c in their build scripts instead.

		pwsh -NoProfile -File development/build_mp3.ps1

	Needs Visual Studio with its C++ tools, and the Android NDK in ODIN_ANDROID_NDK
#>
$ErrorActionPreference = "Stop"
$folder = Join-Path (Split-Path $PSScriptRoot -Parent) "matchbox\mp3"
$source = Join-Path (& odin root) "vendor\miniaudio\src"
$temporary = Join-Path ([IO.Path]::GetTempPath()) "matchbox_mp3"
if (-not $env:ODIN_ANDROID_NDK) { Write-Host "ODIN_ANDROID_NDK is not set"; exit 1 }
$ndk = "$env:ODIN_ANDROID_NDK\toolchains\llvm\prebuilt\windows-x86_64\bin"
$studio = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $studio) { Write-Host "Visual Studio's C++ tools were not found"; exit 1 }
New-Item -ItemType Directory -Force $temporary, "$folder\lib\windows", "$folder\lib\android" | Out-Null

# /Zl names no C runtime, as Odin says which one a program links. /GS- as Odin's code has none of those checks either. /Brepro leaves
# out the date, so the same source makes the same file
$windows = "$folder\lib\windows\mp3.lib"
@"
@call "$studio\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
@cl /nologo /c /O2 /Zl /GS- /Gy /Brepro /w "/I$source" "/Fo$temporary\mp3.obj" "$folder\mp3.c" || exit /b 1
@lib /nologo /Brepro "/out:$windows" "$temporary\mp3.obj" || exit /b 1
"@ | Set-Content "$temporary\build.bat"
& cmd /c "$temporary\build.bat"
if ($LASTEXITCODE -ne 0) { exit 1 }

$android = "$folder\lib\android\libmp3.a"
& "$ndk\clang.exe" --target=aarch64-linux-android29 -c "$folder\mp3.c" "-I$source" -o "$temporary\mp3.o" -O2 -w -fPIC -ffunction-sections -fno-ident
if ($LASTEXITCODE -ne 0) { exit 1 }
if (Test-Path $android) { Remove-Item $android } # ar adds to one that is there
& "$ndk\llvm-ar.exe" rcsD $android "$temporary\mp3.o"
if ($LASTEXITCODE -ne 0) { exit 1 }
$windows, $android | ForEach-Object { Write-Host "$_, $((Get-Item $_).Length) bytes" }
