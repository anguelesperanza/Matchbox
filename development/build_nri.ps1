# Builds NRI's static libraries into matchbox/nri/lib/<target>/ from an NRI checkout at the commit the bindings match (06ff6f6).
#   powershell -NoProfile -File development/build_nri.ps1 -Source <nri checkout> -Target windows
#   powershell -NoProfile -File development/build_nri.ps1 -Source <nri checkout> -Target android
# NRI changes its structs without changing its version number, so the libraries and matchbox/nri/*.odin must come from one commit.
param(
	[Parameter(Mandatory)][string]$Source,
	[Parameter(Mandatory)][ValidateSet("windows", "android")][string]$Target,
	[string]$Ndk = "C:/Users/King-/other-tools/android/android-ndk-r29"
)
$ErrorActionPreference = "Stop"
$repo = Split-Path $PSScriptRoot -Parent
$out = Join-Path $repo "matchbox/nri/lib/$Target"
$build = Join-Path $Source "build-matchbox-$Target"

$commit = git -C $Source rev-parse --short=7 HEAD
if ($commit -ne "06ff6f6") { Write-Warning "NRI checkout is at $commit, not 06ff6f6: the bindings in matchbox/nri may not match" }

# AGS, NVAPI and the Agility SDK each bring a DLL or a download the games would have to ship; none is needed to draw.
# The static CRT (/MT) matches what Odin links on Windows, so the C++ runtime is not a second DLL either.
$common = @(
	"-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release", "-DNRI_STATIC_LIBRARY=ON",
	"-DNRI_ENABLE_VK_SUPPORT=ON", "-DNRI_ENABLE_VALIDATION_SUPPORT=ON", "-DNRI_ENABLE_NONE_SUPPORT=ON",
	"-DNRI_ENABLE_AMDAGS=OFF", "-DNRI_ENABLE_NVAPI=OFF", "-DNRI_ENABLE_AGILITY_SDK_SUPPORT=OFF",
	"-DNRI_ENABLE_NVTX_SUPPORT=OFF", "-DNRI_ENABLE_WGPU_SUPPORT=OFF", "-DNRI_ENABLE_IMGUI_EXTENSION=OFF"
)

if ($Target -eq "windows") {
	$vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -property installationPath
	$vcvars = Join-Path $vs "VC\Auxiliary\Build\vcvars64.bat"
	$cmakeArgs = $common + @("-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded", "-DCMAKE_C_COMPILER=cl", "-DCMAKE_CXX_COMPILER=cl",
		"-DNRI_ENABLE_D3D11_SUPPORT=ON", "-DNRI_ENABLE_D3D12_SUPPORT=ON")
	$configure = "cmake -S `"$Source`" -B `"$build`" " + ($cmakeArgs -join " ")
	cmd /c "`"$vcvars`" >nul && $configure && cmake --build `"$build`""
	$pattern = "*.lib"
} else {
	$cmakeArgs = $common + @("-DCMAKE_TOOLCHAIN_FILE=$Ndk/build/cmake/android.toolchain.cmake", "-DANDROID_ABI=arm64-v8a",
		"-DANDROID_PLATFORM=android-29", "-DANDROID_STL=c++_static")
	cmake -S $Source -B $build @cmakeArgs
	if ($LASTEXITCODE -eq 0) { cmake --build $build }
	$pattern = "*.a"
}
if ($LASTEXITCODE -ne 0) { throw "NRI build failed" }

# NRI puts its main library in _Bin and the backends in the build folder
New-Item -ItemType Directory -Force $out | Out-Null
Remove-Item "$out/$pattern" -ErrorAction SilentlyContinue
Get-ChildItem -Recurse -Path (Join-Path $Source "_Bin"), $build -Filter $pattern |
	Where-Object { $_.Name -match "NRI" -and $_.FullName -notmatch "CMakeFiles" } |
	Copy-Item -Destination $out
Get-ChildItem $out | Select-Object Name, Length
