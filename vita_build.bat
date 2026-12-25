@echo off
setlocal enabledelayedexpansion
:: ---------------------------------------------------------------
:: Builds a .vpk for the PS Vita. Based on vito's NewProjectTemplate\build.bat
:: (the separate vito repository); the differences are marked "Matchbox:".
::
:: vita_build.bat examples\handheld-boot
:: ---------------------------------------------------------------
:: Project settings -- update these for your project
::
:: TITLE_ID must be exactly 9 characters: 4 letters + 5 digits.
:: ---------------------------------------------------------------
set TARGET=MyGame
set TITLE_ID=MBOX00001
set TITLE=My Game
:: Matchbox: the game to build: the folder given, or the one at the repository root when
:: none is. Assets and main.c stay at the root, as for 3ds_build.bat
set SRC=%~1
if "%SRC%"=="" set SRC=.
:: Matchbox: what gets built is matchbox\handheld_entry, which imports the game through this
:: collection, so the game needs no entry file and its package can have any name
for %%I in ("%SRC%") do set "GAME_DIR=%%~fI"
:: ---------------------------------------------------------------
:: VitaSDK - default install location of vdpm's bootstrap-vitasdk.ps1.
:: Override by setting VITASDK before running this script.
:: ---------------------------------------------------------------
if "%VITASDK%"=="" set VITASDK=C:\vitasdk
set PATH=%VITASDK%\bin;%PATH%
where arm-vita-eabi-gcc >nul 2>nul
if errorlevel 1 (
    echo arm-vita-eabi-gcc not found. Check VITASDK=%VITASDK%
    exit /b 1
)
:: ---------------------------------------------------------------
:: Folder layout
:: ---------------------------------------------------------------
set BUILD=build
set ODINASM=odin_asm
:: Matchbox: the bindings live in matchbox\vito, not ..\lib
set LIB=matchbox\vito
:: C files compiled with the project, one per lib\<name>\bridge.c. libm makes Odin's
:: maths work; sce is needed by gfx.
set BRIDGES=libm sce
set BRIDGE_OPT=-O2
set ARCH=-march=armv7-a -mtune=cortex-a9 -mfpu=neon -mfloat-abi=hard
:: ---------------------------------------------------------------
:: Clean previous build
:: ---------------------------------------------------------------
if exist %BUILD%   rd /s /q %BUILD%
if exist %ODINASM% rd /s /q %ODINASM%
mkdir %BUILD%
mkdir %ODINASM%
:: ---------------------------------------------------------------
:: Matchbox: stage the assets the way 3ds_build.bat does -- shared ones from assets\, the
:: Vita's own from assets\vita\, which win when both have a file -- so the .vpk carries
:: app0:/assets/images and app0:/assets/audio and nothing meant for another target
:: ---------------------------------------------------------------
set STAGE=%BUILD%\assets_stage
set MODELPACK=tools\modelpack.exe
set MODELOUT=%STAGE%\models
mkdir %STAGE%\images
mkdir %STAGE%\audio
call :stage_images assets\images
call :stage_images assets\vita\images
if exist assets\audio       xcopy /E /Y /I assets\audio       %STAGE%\audio  >nul
if exist assets\vita\audio  xcopy /E /Y /I assets\vita\audio  %STAGE%\audio  >nul
:: A game's shaders, built by its build_shaders.bat (mbsc, then psp2cgc), as app0:/assets/shaders/<name>_v.gxp, _f.gxp and .vita.refl
if exist assets\vita\shaders  xcopy /E /Y /I assets\vita\shaders  %STAGE%\shaders >nul
:: A game in its own folder brings its own assets, which win over the root's, as in 3ds_build.bat.
:: Without this its images never reached the .vpk and load_texture panicked on the Vita
if not "%SRC%"=="." (
    call :stage_images %SRC%\assets\images
    call :stage_images %SRC%\assets\vita\images
    if exist %SRC%\assets\audio       xcopy /E /Y /I %SRC%\assets\audio       %STAGE%\audio  >nul
    if exist %SRC%\assets\vita\audio  xcopy /E /Y /I %SRC%\assets\vita\audio  %STAGE%\audio  >nul
    if exist %SRC%\assets\vita\shaders  xcopy /E /Y /I %SRC%\assets\vita\shaders  %STAGE%\shaders >nul
)
:: Matchbox: the models, packed as app0:/assets/models/<name>.mbm, with the images each uses
:: joining the staged images. The Vita's own folder wins, as for images
echo Converting models...
call :pack_models assets\models
if errorlevel 1 goto :fail
call :pack_models assets\vita\models
if errorlevel 1 goto :fail
if not "%SRC%"=="." (
    call :pack_models %SRC%\assets\models
    if errorlevel 1 goto :fail
    call :pack_models %SRC%\assets\vita\models
    if errorlevel 1 goto :fail
)
:: Matchbox: the levels, as app0:/assets/levels/<name>.json, in the same order as the models
echo Copying levels...
call :copy_levels assets\levels %STAGE%\levels
call :copy_levels assets\vita\levels %STAGE%\levels
if not "%SRC%"=="." (
    call :copy_levels %SRC%\assets\levels %STAGE%\levels
    call :copy_levels %SRC%\assets\vita\levels %STAGE%\levels
)
:: Matchbox: the game's data files (load_data_bytes), as app0:/assets/data/<path>, copied as they
:: are in the same order, so the Vita's own copy wins
echo Copying data...
call :copy_data assets\data %STAGE%\data
call :copy_data assets\vita\data %STAGE%\data
if not "%SRC%"=="." (
    call :copy_data %SRC%\assets\data %STAGE%\data
    call :copy_data %SRC%\assets\vita\data %STAGE%\data
)
:: The Vita's own files, listed for get_asset (see :list_target_assets)
call :list_target_assets assets\vita %STAGE%\target_assets.txt
if not "%SRC%"=="." call :list_target_assets %SRC%\assets\vita %STAGE%\target_assets.txt
echo.
echo === Building %TARGET% ===
:: ---------------------------------------------------------------
:: Compile Odin -> ARM assembly
:: Matchbox: -define:MATCHBOX_VITA=true picks the Vita's files (matchbox\target.odin)
:: ---------------------------------------------------------------
echo.
echo Building Odin assembly...
odin build matchbox\handheld_entry -collection:matchbox_game="%GAME_DIR%" -target:freestanding_arm32 -o:speed -build-mode:asm -no-entry-point -min-link-libs -no-thread-local -microarch:cortex-a9 -define:MATCHBOX_VITA=true
if errorlevel 1 goto :fail
for %%f in (*.S) do (
    ren "%%f" "%%~nf.odin.s"
    move "%%~nf.odin.s" "%ODINASM%\" >nul
)
echo Compiling Odin assembly...
for %%f in (%ODINASM%\*.odin.s) do (
    echo  - %%f
    arm-vita-eabi-gcc -c "%%f" -o "%BUILD%\%%~nf.o" %ARCH%
    if errorlevel 1 goto :fail
    REM Odin emits soft-float objects; VitaSDK is hard-float and ld rejects the mix
    REM unless the ABI attributes are dropped. Floats cross into SCE libs via bridge.c.
    REM libm calls made by Odin (sinf, fmaxf, ...) are renamed to the vito_* wrappers
    REM in matchbox\vito\libm\bridge.c, which convert between the two float conventions.
    REM Weak, since Odin defines a few of them itself on freestanding (fmaf, floorf: nightly
    REM of 2026-12), in software: the wrappers, which use the FPU, have to be the ones that win.
    REM Only those by name: weakening all would also let a wrapper that is missing link, as a jump to 0.
    arm-vita-eabi-objcopy --remove-section .ARM.attributes --weaken-symbols="%LIB%\libm\weaken.syms" --redefine-syms="%LIB%\libm\redefine.syms" "%BUILD%\%%~nf.o"
    if errorlevel 1 goto :fail
)
:: ---------------------------------------------------------------
:: Compile main.c entry shim
:: Matchbox: the root main.c, the same one 3ds_build.bat uses. It is plain C with nothing
:: console-specific in it, so one copy serves both
:: ---------------------------------------------------------------
echo.
echo Compiling main.c...
arm-vita-eabi-gcc -c main.c -o "%BUILD%\main.o" %ARCH%
if errorlevel 1 goto :fail
:: ---------------------------------------------------------------
:: Compile library ABI bridges, one per lib\<name>\bridge.c listed in BRIDGES
:: ---------------------------------------------------------------
echo.
echo Compiling lib bridges...
for %%b in (%BRIDGES%) do (
    echo  - %LIB%\%%b\bridge.c
    arm-vita-eabi-gcc -c "%LIB%\%%b\bridge.c" -o "%BUILD%\%%b_bridge.o" %ARCH% %BRIDGE_OPT%
    if errorlevel 1 goto :fail
)
:: ---------------------------------------------------------------
:: Matchbox: compile stb_vorbis, which reads OGG, from the source Odin ships it as, as 3ds_build.bat does
:: ---------------------------------------------------------------
for /f "delims=" %%r in ('odin root') do set "ODIN_FOLDER=%%r"
arm-vita-eabi-gcc -c "%ODIN_FOLDER%vendor\stb\src\stb_vorbis.c" -o "%BUILD%\stb_vorbis.o" %ARCH% -O2 -w
if errorlevel 1 goto :fail
:: And the MP3 decoder, out of Odin's miniaudio (matchbox\mp3\mp3.c)
arm-vita-eabi-gcc -c "matchbox\mp3\mp3.c" -I"%ODIN_FOLDER%vendor\miniaudio\src" -o "%BUILD%\mp3.o" %ARCH% -O2 -w
if errorlevel 1 goto :fail
:: ---------------------------------------------------------------
:: Box3D, for a game that calls it and no other: its functions are named in the assembly then.
:: tools\build_box3d.ps1 makes the library the first time
:: ---------------------------------------------------------------
set BOX3D=
findstr /m /c:"b3CreateWorld" "%ODINASM%\*.odin.s" >nul 2>nul
if not errorlevel 1 (
    pwsh -NoProfile -File tools\build_box3d.ps1 -Target vita
    if errorlevel 1 goto :fail
    set BOX3D=native\vita\libbox3d.a -Wl,--no-enum-size-warning
)
:: ---------------------------------------------------------------
:: Link ELF (stub libs resolve SCE imports at load time)
:: ---------------------------------------------------------------
set OBJ=
for %%f in (%BUILD%\*.o) do set OBJ=!OBJ! %%f
echo.
echo Linking ELF...
:: -Wl,-q keeps relocations in the ELF. vita-elf-create turns them into .sce.rel so
:: the loader can relocate the module (real hardware randomizes the load address).
:: __sce_headroom leaves 64 KiB between the code and data segments. vita-elf-create
:: appends its SCE metadata to the code segment without checking that it fits; when
:: the code ended just below a 64 KiB boundary it overflowed and the tool crashed
:: (exit -1073740940, then "Cannot generate module NID" from vita-make-fself).
arm-vita-eabi-gcc -o "%BUILD%\%TARGET%.elf" %OBJ% %BOX3D% %ARCH% -Wl,-q -Wl,--defsym,__sce_headroom=0x10000 ^
    -lSceDisplay_stub -lSceGxm_stub -lSceSysmodule_stub -lSceCtrl_stub -lSceTouch_stub -lSceMotion_stub -lSceKernelThreadMgr_stub -lSceIofilemgr_stub -lSceAudio_stub ^
    -lScePgf_stub -lScePvf_stub -lSceCommonDialog_stub -lSceAppMgr_stub -lSceAppUtil_stub -lScePower_stub -lSceSysmem_stub -lSceLibKernel_stub ^
    -lpng16 -lz -lm
if errorlevel 1 goto :fail
:: ---------------------------------------------------------------
:: Package: ELF -> velf -> eboot.bin, param.sfo -> .vpk
:: ---------------------------------------------------------------
echo.
echo Packaging VPK...
vita-elf-create "%BUILD%\%TARGET%.elf" "%BUILD%\%TARGET%.velf"
REM A crash gives a negative exit code, which "if errorlevel 1" does not catch.
if not "%errorlevel%"=="0" goto :fail
vita-make-fself -c "%BUILD%\%TARGET%.velf" "%BUILD%\eboot.bin"
if errorlevel 1 goto :fail
vita-mksfoex -s TITLE_ID=%TITLE_ID% "%TITLE%" "%BUILD%\param.sfo"
if errorlevel 1 goto :fail
:: Matchbox: the staged assets are packed as app0:/assets/..., and sce_sys\ (LiveArea icon
:: and pictures) as sce_sys/... when it exists
set VPK_ADD=-a %STAGE%=assets
if exist sce_sys set VPK_ADD=!VPK_ADD! -a sce_sys=sce_sys
vita-pack-vpk -s "%BUILD%\param.sfo" -b "%BUILD%\eboot.bin" !VPK_ADD! "%TARGET%.vpk"
if errorlevel 1 goto :fail
echo.
echo Build complete: %TARGET%.vpk
exit /b 0
:: ---------------------------------------------------------------
:: Copies one images folder into the stage, over what is there. A .meta describes the
:: picture beside it, so an image that replaces a staged one takes the staged .meta out
:: first: the Vita's own smaller copy read with the PC's .meta gets the wrong ppu and grid.
:: Its own .meta, when it has one, comes in with it. The same as in 3ds_build.bat
:: ---------------------------------------------------------------
:stage_images
if not exist "%~1" exit /b 0
set "FROM=%CD%\%~1\"
for /r "%~1" %%f in (*.png *.jpg *.jpeg) do (
    set "NAME=%%~dpnf"
    set "NAME=!NAME:%FROM%=!"
    if exist "%STAGE%\images\!NAME!.meta" del "%STAGE%\images\!NAME!.meta"
)
xcopy /E /Y /I "%~1" %STAGE%\images >nul
exit /b 0
:: ---------------------------------------------------------------
:: Matchbox: turns every glTF in one models folder into %MODELOUT%\<name>.mbm with
:: tools\modelpack.exe, and writes the images each uses into the stage's images\models\, so
:: the image step converts them like any other image. A later folder's model of the same name
:: replaces an earlier one's, as images do
:: ---------------------------------------------------------------
:pack_models
if not exist "%~1" exit /b 0
for %%m in ("%~1\*.gltf" "%~1\*.glb") do (
    if not exist "%MODELPACK%" (
        echo %MODELPACK% is missing. Build it with: odin build tools/modelpack.odin -file -out:tools/modelpack.exe
        exit /b 1
    )
    "%MODELPACK%" "%%~m" "%MODELOUT%" "%STAGE%\images" 64
    if errorlevel 1 exit /b 1
)
exit /b 0
:: ---------------------------------------------------------------
:: Matchbox: copies one levels folder's level files into %~2, subfolders kept, over what is
:: there. .level as well as .json: Stargate still opens levels saved before the change to .json.
:: The same as in 3ds_build.bat
:: ---------------------------------------------------------------
:copy_levels
if not exist "%~1" exit /b 0
for %%e in (json level) do xcopy /S /Y "%~1\*.%%e" "%~2\" >nul 2>nul
exit /b 0
:: ---------------------------------------------------------------
:: Matchbox: copies one data folder into %~2, every file and subfolder, over what is there.
:: The same as in 3ds_build.bat
:: ---------------------------------------------------------------
:: Matchbox: appends every file under %~1 (assets\<target>) to %~2, one a line, as its path from
:: there ("images\x\meme.png"). get_asset reads the list when a name matches more than one file:
:: the build merges the target's folder into the shared one, so the list is all that says which came
:: from the target, whose copy wins (#47). The redirect goes first so a name ending in a digit is not
:: read as a file handle
:list_target_assets
if not exist "%~1" exit /b 0
set "LIST_ROOT=%~f1\"
for /r "%~1" %%f in (*) do (
    set "LIST_FILE=%%f"
    >>"%~2" echo !LIST_FILE:%LIST_ROOT%=!
)
exit /b 0

:copy_data
if not exist "%~1" exit /b 0
xcopy /E /Y /I "%~1" "%~2" >nul
exit /b 0
:fail
echo.
echo Build FAILED
exit /b 1
