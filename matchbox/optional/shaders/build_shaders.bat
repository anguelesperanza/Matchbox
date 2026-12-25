@echo off
rem Regenerates the files beside each .mbs in this folder, for PC, the 3DS and the Vita. Run it after editing one.
rem Needs tools\mbsc\mbsc.exe, picasso (devkitPro) and psp2cgc (the vito repository next to Matchbox, or set PSP2CGC).
rem psx, psx_skinned and psx_post are PC only: their HLSL is not rebuilt here, only the bytecode made from it (the last loop).
setlocal
cd /d "%~dp0"
set MBSC=..\..\..\tools\mbsc\mbsc.exe
set PATH=C:\devkitPro\tools\bin;%PATH%
if not defined PSP2CGC set PSP2CGC=%~dp0..\..\..\..\vito\tools\psp2cgc.exe
for %%S in (water dreamcast_water sand toon dissolve hologram shield crt lava haze snow) do (
	echo %%S
	%MBSC% %%S.mbs -target:pc --emit-hlsl -o:%%S.pc.hlsl || exit /b 1
	%MBSC% %%S.mbs -target:pc --emit-reflection -o:%%S.pc.refl || exit /b 1
	%MBSC% %%S.pc.hlsl --emit-bytecode -o:%%S || exit /b 1
	%MBSC% %%S.mbs -target:3ds --emit-pica -o:%%S.3ds || exit /b 1
	%MBSC% %%S.mbs -target:3ds --emit-reflection -o:%%S.3ds.refl || exit /b 1
	picasso -o %%S.3ds.shbin %%S.3ds.v.pica || exit /b 1
	%MBSC% %%S.mbs -target:vita --emit-cg -o:%%S || exit /b 1
	"%PSP2CGC%" -profile sce_vp_psp2 -W4 -nocolor -o %%S_v.gxp %%S_v.cg || exit /b 1
	"%PSP2CGC%" -profile sce_fp_psp2 -W4 -nocolor -o %%S_f.gxp %%S_f.cg || exit /b 1
	%MBSC% %%S.mbs -target:vita --emit-reflection -o:%%S.vita.refl || exit /b 1
	del %%S_v.cg %%S_f.cg
)
rem mtoon is PC and Android only: light_toon is written for no other target. psx_no_dither is PC only, as psx is
for %%S in (mtoon mtoon_skinned psx_no_dither psx_no_dither_skinned psx_no_dither_post) do (
	echo %%S
	%MBSC% %%S.mbs -target:pc --emit-hlsl -o:%%S.pc.hlsl || exit /b 1
	%MBSC% %%S.mbs -target:pc --emit-reflection -o:%%S.pc.refl || exit /b 1
	%MBSC% %%S.pc.hlsl --emit-bytecode -o:%%S || exit /b 1
)
for %%S in (psx psx_skinned psx_post) do (
	echo %%S
	%MBSC% %%S.pc.hlsl --emit-bytecode -o:%%S || exit /b 1
)
echo shaders built
