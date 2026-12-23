<#
	Builds Box3D for a handheld or Android, from the C source Odin ships it as (vendor/box3d/src), into native\<target>.
	3ds_build.bat, vita_build.bat and android_build.bat run it for a game that uses physics; it does nothing when the library is there
	already and Odin has not changed since.

		pwsh -NoProfile -File tools/build_box3d.ps1 -Target 3ds      (or vita, android; add -Force to build it again)

	Three things make Odin's bindings (vendor:box3d) able to call it on the two consoles, and none of them gives an error when missing, only wrong numbers:

	- BOX3D_EXPORT as pcs("aapcs"). Odin's freestanding ARM code passes floats in integer registers, where both consoles' C takes them in
	  the FPU's. Every public function carries this macro, so each one takes Odin's way in and the rest of the library stays as it is:
	  no bridge.c to write. It does not reach a callback of the game's that takes or returns a float (b3CastResultFcn and three more)
	- -fno-short-enums. These compilers make a small enum one byte, and the bindings have it as a C int
	- A wrapper round every function that returns two to four floats and nothing else (b3Vec3, b3Pos, b3Quat, b3CosSin): Odin looks for those in r0 to r3, as if
	  the FPU's rule still held, where C writes them to an address it is given. Any other struct is returned the way C does it. The wrapper returns
	  the same bytes as a 16-byte vector, which C does put in r0 to r3. They are written from Box3D's headers, so a new version brings its own
#>
param([Parameter(Mandatory)][ValidateSet("3ds", "vita", "android")][string]$Target, [switch]$Force)
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$source = Join-Path (& odin root) "vendor\box3d\src"
$out = Join-Path $root "native\$Target"
$library = "$out\libbox3d.a"
$stamp = "$out\odin_version.txt"
$version = (& odin version) -join ""
if (-not $Force -and (Test-Path $library) -and (Test-Path $stamp) -and (Get-Content $stamp -Raw).Trim() -eq $version.Trim()) { exit 0 }

if ($Target -eq "3ds") {
	$tools = "C:\devkitPro\devkitARM\bin\arm-none-eabi-"
	$machine = "-march=armv6k", "-mtune=mpcore", "-mfloat-abi=hard", "-mtp=soft", "-D__3DS__"
} elseif ($Target -eq "vita") {
	$sdk = if ($env:VITASDK) { $env:VITASDK } else { "C:\vitasdk" }
	$tools = "$sdk\bin\arm-vita-eabi-"
	$machine = "-march=armv7-a", "-mtune=cortex-a9", "-mfpu=neon", "-mfloat-abi=hard"
} else {
	# Odin and C agree on how to call each other on arm64, so none of the above. The NDK is android_build.bat's
	if (-not $env:ODIN_ANDROID_NDK) { Write-Host "ODIN_ANDROID_NDK is not set"; exit 1 }
	$tools = "$env:ODIN_ANDROID_NDK\toolchains\llvm\prebuilt\windows-x86_64\bin\"
	$machine = "--target=aarch64-linux-android29", "-fPIC"
}
$is_console = $Target -ne "android"
$compiler = if ($is_console) { "${tools}gcc.exe" } else { "${tools}clang.exe" }
$archiver = if ($is_console) { "${tools}ar.exe" } else { "${tools}llvm-ar.exe" }
# fp-contract off, as Box3D's own build has it: a fused multiply-add rounds once where two steps round twice, and the same scene would end differently on each target.
# mesh.c assigns an int* to an int32_t*, which is a long* here: the same size, and an error only by name
$flags = $machine + @("-std=gnu17", "-O2", "-ffp-contract=off", "-fno-short-enums", "-ffunction-sections", "-fdata-sections",
	"-Wno-incompatible-pointer-types", "-I$source\include")
if ($is_console) { $flags += "-include", "$out\odin_calls.h", "-Wno-psabi" }

if (Test-Path $out) { Remove-Item "$out\*.o", "$out\*.a", "$out\*.txt", "$out\*.c" -ErrorAction SilentlyContinue }
New-Item -ItemType Directory -Force $out | Out-Null
Set-Content "$out\odin_calls.h" '#define BOX3D_EXPORT __attribute__((pcs("aapcs")))' # a header, since the quotes do not survive a command line
Write-Host "Building Box3D for the $Target..."
$failed = Get-ChildItem "$source\src\*.c" | ForEach-Object -ThrottleLimit 6 -Parallel {
	# The bindings' own checks call b3InternalAssert, which is only there without NDEBUG: core.c has it, and none of the solver's work
	$assert = if ($_.BaseName -eq "core") { "-DB3_ENABLE_ASSERT" } else { "-DNDEBUG" }
	$message = & $using:compiler $assert -c $_.FullName -o "$($using:out)\$($_.BaseName).o" @using:flags 2>&1
	if ($LASTEXITCODE -ne 0) { "$($_.Name): $($message | Select-Object -First 6 | Out-String)" }
}
if ($failed) { Write-Host ($failed -join "`n"); exit 1 }

if ($is_console) {
	# The wrappers take the functions' names, and the functions become <name>_c for them and for the rest of the library
	$headers = Get-ChildItem "$source\include\box3d\*.h" | ForEach-Object { Get-Content $_ -Raw } | Out-String
	$found = [regex]::Matches($headers, 'B3_API\s+(b3Vec3|b3Pos|b3Quat|b3CosSin)\s+(b3\w+)\s*\(([^)]*)\)\s*;')
	if ($found.Count -eq 0) { Write-Host "No function returning floats was found in Box3D's headers"; exit 1 }
	$code = @('#include "box3d/box3d.h"', '#include "box3d/collision.h"', 'typedef unsigned Registers __attribute__((vector_size(16)));')
	$renames = @()
	foreach ($match in $found) {
		$type, $name, $parameters = $match.Groups[1].Value, $match.Groups[2].Value, ($match.Groups[3].Value -replace '\s+', ' ').Trim()
		$arguments = if ($parameters -eq "void") { "" } else { ($parameters -split "," | ForEach-Object { [regex]::Match($_, '(\w+)\s*$').Value }) -join ", " }
		$code += "BOX3D_EXPORT Registers ${name}_odin($parameters) { union { $type value; Registers registers; } out = {0}; out.value = $name($arguments); return out.registers; }"
		$renames += "$name ${name}_c", "${name}_odin $name"
	}
	Set-Content "$out\wrappers.c" $code
	Set-Content "$out\renames.txt" $renames
	& $compiler -DNDEBUG -c "$out\wrappers.c" -o "$out\wrappers.o" @flags
	if ($LASTEXITCODE -ne 0) { exit 1 }
	Write-Host "$($found.Count) functions wrapped"
}

& $archiver rcs $library (Get-ChildItem "$out\*.o").FullName
if ($LASTEXITCODE -ne 0) { exit 1 }
if ($is_console) {
	& "${tools}objcopy.exe" "--redefine-syms=$out\renames.txt" $library
	if ($LASTEXITCODE -ne 0) { exit 1 }
}
Remove-Item "$out\*.o"

# A step takes up to about 50 KB of stack (b3DynamicTree_Rebuild alone 24), more than the 32 a 3DS program is given: Matchbox asks for 1 MB (__stacksize__)
Set-Content $stamp $version
