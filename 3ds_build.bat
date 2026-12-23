@echo off
setlocal enabledelayedexpansion
:: ---------------------------------------------------------------
:: Tool paths — local copies relative to this project.
::
:: To use PATH-installed versions instead, change lines 9-10 to:
::   set TRITEX=tritex
::   set MP3TOWAV=mp3towav
:: ---------------------------------------------------------------
set TRITEX=tools\tritex.exe
set MP3TOWAV=tools\mp3towav.exe
set MODELPACK=tools\modelpack.exe
:: ---------------------------------------------------------------
:: Project settings — update these for your project
:: ---------------------------------------------------------------
set TARGET=MyGame
:: The game to build: the folder given (3ds_build.bat examples\handheld-boot), or the
:: one at the repository root when none is. Assets, romfs and main.c stay at the root
set SRC=%~1
if "%SRC%"=="" set SRC=.
:: What gets built is matchbox\handheld_entry, which imports the game through this collection,
:: so the game needs no entry file and its package can have any name
for %%I in ("%SRC%") do set "GAME_DIR=%%~fI"
set DEVKITPRO=C:\devkitPro
set DEVKITARM=%DEVKITPRO%\devkitARM
set PATH=%DEVKITARM%\bin;%DEVKITPRO%\tools\bin;%PATH%
:: ---------------------------------------------------------------
:: Folder layout
:: ---------------------------------------------------------------
set BUILD=build
set ROMFS=romfs
set GFXOUT=%ROMFS%\gfx
set AUDIOOUT=%ROMFS%\audio
set MODELOUT=%ROMFS%\models
set ODINASM=odin_asm
set IMAGES=assets\3ds\images
set AUDIO=assets\3ds\audio
:: Shared library root (relative to this project at the repo root)
set LIB=matchbox\o3dx
:: ---------------------------------------------------------------
:: Clean previous build
:: ---------------------------------------------------------------
if exist %BUILD%   rd /s /q %BUILD%
if exist %ODINASM% rd /s /q %ODINASM%
:: ---------------------------------------------------------------
:: Create output folders
:: ---------------------------------------------------------------
mkdir %BUILD%

set STAGE=%BUILD%\assets_stage
mkdir %STAGE%\images
mkdir %STAGE%\audio

call :stage_images assets\images
call :stage_images assets\3ds\images
if exist assets\audio      xcopy /E /Y /I assets\audio      %STAGE%\audio  >nul
if exist assets\3ds\audio  xcopy /E /Y /I assets\3ds\audio  %STAGE%\audio  >nul

:: A game in its own folder can bring its own assets, which win over the root's. Same
:: order inside: shared first, then the 3DS's own
if not "%SRC%"=="." (
    call :stage_images %SRC%\assets\images
    call :stage_images %SRC%\assets\3ds\images
    if exist %SRC%\assets\audio      xcopy /E /Y /I %SRC%\assets\audio      %STAGE%\audio  >nul
    if exist %SRC%\assets\3ds\audio  xcopy /E /Y /I %SRC%\assets\3ds\audio  %STAGE%\audio  >nul
)

:: Matchbox: the models, before the images, since each model's images join the stage. The
:: game's own folder wins, then the 3DS's own, as for images. romfs\models is emptied first, so
:: a model taken out of assets is taken out of the build too
if exist %MODELOUT% rd /s /q %MODELOUT%
echo Converting models...
call :pack_models assets\models
if errorlevel 1 goto :fail
call :pack_models assets\3ds\models
if errorlevel 1 goto :fail
if not "%SRC%"=="." (
    call :pack_models %SRC%\assets\models
    if errorlevel 1 goto :fail
    call :pack_models %SRC%\assets\3ds\models
    if errorlevel 1 goto :fail
)

:: Matchbox: the levels, as romfs:/levels/<name>.json, in the same order as the models, so the
:: 3DS's own copy wins. Emptied first for the same reason as romfs\models
if exist %ROMFS%\levels rd /s /q %ROMFS%\levels
echo Copying levels...
call :copy_levels assets\levels %ROMFS%\levels
call :copy_levels assets\3ds\levels %ROMFS%\levels
if not "%SRC%"=="." (
    call :copy_levels %SRC%\assets\levels %ROMFS%\levels
    call :copy_levels %SRC%\assets\3ds\levels %ROMFS%\levels
)

:: Matchbox: the game's data files (load_data_bytes), as romfs:/data/<path>, copied as they are in
:: the same order, so the 3DS's own copy wins. Emptied first, so a file taken out of assets goes too
if exist %ROMFS%\data rd /s /q %ROMFS%\data
echo Copying data...
call :copy_data assets\data %ROMFS%\data
call :copy_data assets\3ds\data %ROMFS%\data
if not "%SRC%"=="." (
    call :copy_data %SRC%\assets\data %ROMFS%\data
    call :copy_data %SRC%\assets\3ds\data %ROMFS%\data
)

set IMAGES=%STAGE%\images
:: The full path, to cut off the front of each image's path and keep the subfolders after it
set IMAGES_FULL=%CD%\%IMAGES%\
set AUDIO=%STAGE%\audio

if not exist %ROMFS%    mkdir %ROMFS%
:: The 3DS's own files, listed for get_asset (see :list_target_assets)
if exist %ROMFS%\target_assets.txt del %ROMFS%\target_assets.txt
call :list_target_assets assets\3ds %ROMFS%\target_assets.txt
if not "%SRC%"=="." call :list_target_assets %SRC%\assets\3ds %ROMFS%\target_assets.txt
if not exist %GFXOUT%   mkdir %GFXOUT%
if exist %AUDIOOUT% rd /s /q %AUDIOOUT%
mkdir %AUDIOOUT%
mkdir %ODINASM%
echo.
echo === Building %TARGET% ===
echo.
:: ---------------------------------------------------------------
:: Pass 1 — atlas folders: any folder containing a .t3s file is
:: converted as a multi-sprite atlas (e.g. animation frames).
:: ---------------------------------------------------------------
echo Converting images...
set T3S_FOUND=0
for /r %IMAGES% %%t in (*.t3s) do (
    set T3S_FOUND=1
    echo  - %%t [atlas]
    "%TRITEX%" -a -o "%GFXOUT%\%%~nt.t3x" -i "%%t"
    if errorlevel 1 goto :fail
)
if "%T3S_FOUND%"=="0" echo  - No .t3s atlas files found.
:: ---------------------------------------------------------------
:: Pass 2 — standalone images: convert any PNG/JPG that does NOT
:: live in a folder that already has a .t3s (those belong to pass 1).
:: Each keeps its subfolder (images\enemies\bat.png -> gfx\enemies\bat.t3x),
:: which is the path load_texture looks for, and its .meta goes beside it.
:: ---------------------------------------------------------------
set IMG_FOUND=0
for /r %IMAGES% %%f in (*.png *.jpg *.jpeg) do (
    set "IMG_DIR=%%~dpf"
    set "SKIP=0"
    for %%t in ("!IMG_DIR!*.t3s") do set "SKIP=1"
    if "!SKIP!"=="0" (
        set IMG_FOUND=1
        set "SUBFOLDER=!IMG_DIR:%IMAGES_FULL%=!"
        if not exist "%GFXOUT%\!SUBFOLDER!" mkdir "%GFXOUT%\!SUBFOLDER!"
        echo  - %%f
        "%TRITEX%" "%%f" "%GFXOUT%\!SUBFOLDER!%%~nf.t3x"
        if errorlevel 1 goto :fail
        if exist "%%~dpnf.meta" copy /Y "%%~dpnf.meta" "%GFXOUT%\!SUBFOLDER!%%~nf.meta" >nul
    )
)
if "%IMG_FOUND%"=="0" echo  - No standalone images found.
:: ---------------------------------------------------------------
:: Convert MP3 → WAV
:: NDSP requires uncompressed PCM; MP3 cannot be played directly.
:: Converted WAVs are written into assets\audio alongside originals.
:: ---------------------------------------------------------------
echo.
echo Converting MP3 audio...
set MP3_FOUND=0
for /r %AUDIO% %%f in (*.mp3) do set MP3_FOUND=1
if "%MP3_FOUND%"=="1" (
    for /r %AUDIO% %%f in (*.mp3) do (
        echo  - %%f
        "%MP3TOWAV%" "%%f" "%%~dpnf.wav"
        if errorlevel 1 goto :fail
    )
) else (
    echo  - No MP3 files found, skipping.
)
:: ---------------------------------------------------------------
:: Copy WAV/OGG audio → romfs\audio  (MP3 excluded — convert above), subfolders kept, since
:: load_audio("ui\click.wav") looks there. Emptied first, so a sound taken out of assets goes too
:: ---------------------------------------------------------------
echo.
echo Copying audio...
set AUDIO_FOUND=0
for /r %AUDIO% %%f in (*.wav *.ogg) do set AUDIO_FOUND=1
if "%AUDIO_FOUND%"=="1" (
    for %%e in (wav ogg) do xcopy /S /Y "%AUDIO%\*.%%e" "%AUDIOOUT%\" 2>nul
) else (
    echo  - No audio found in %AUDIO%, skipping.
)
:: ---------------------------------------------------------------
:: Assemble the shaders. matchbox\shaders\mesh.3ds.v.pica, mesh_lit.3ds.v.pica and
:: mesh_vertex_lit.3ds.v.pica are generated by mbsc from mesh.mbs, mesh_lit.mbs and mesh_vertex_lit.mbs
:: (committed, like mesh.pc.hlsl); picasso turns each into the .shbin init loads from romfs
:: ---------------------------------------------------------------
echo.
echo Assembling shaders...
if not exist %ROMFS%\shaders mkdir %ROMFS%\shaders
picasso -o %ROMFS%\shaders\mesh.shbin matchbox\shaders\mesh.3ds.v.pica
if errorlevel 1 goto :fail
picasso -o %ROMFS%\shaders\mesh_lit.shbin matchbox\shaders\mesh_lit.3ds.v.pica
if errorlevel 1 goto :fail
picasso -o %ROMFS%\shaders\mesh_vertex_lit.shbin matchbox\shaders\mesh_vertex_lit.3ds.v.pica
if errorlevel 1 goto :fail
picasso -o %ROMFS%\shaders\mesh_skinned.shbin matchbox\shaders\mesh_skinned.3ds.v.pica
if errorlevel 1 goto :fail
picasso -o %ROMFS%\shaders\mesh_skinned_lit.shbin matchbox\shaders\mesh_skinned_lit.3ds.v.pica
if errorlevel 1 goto :fail
:: ---------------------------------------------------------------
:: A game's own shaders (load_shader reads them from romfs at run time): the three files
:: mbsc and build_shaders.bat write per shader. A game without the folder gets none, and
:: romfs\shaders is the built-ins alone. Game shader files left by an earlier build are
:: deleted first (the built-ins are named <name>.shbin, never .3ds.), so a shader taken
:: out of the game is taken out of the build
:: ---------------------------------------------------------------
for %%e in (shbin tev refl) do (
    for %%f in (%ROMFS%\shaders\*.3ds.%%e) do del "%%f"
)
call :copy_game_shaders assets\3ds\shaders
if not "%SRC%"=="." call :copy_game_shaders %SRC%\assets\3ds\shaders
:: ---------------------------------------------------------------
:: Compile Odin → ARM assembly
:: ---------------------------------------------------------------
echo.
echo Building Odin assembly...
odin build matchbox\handheld_entry -collection:matchbox_game="%GAME_DIR%" -target:freestanding_arm32 -o:speed -build-mode:asm -no-entry-point -min-link-libs -no-thread-local -microarch:mpcore
if errorlevel 1 goto :fail
echo Moving Odin assembly files...
for %%f in (*.S) do (
    ren "%%f" "%%~nf.odin.s"
    echo .eabi_attribute 28, 1 >> "%%~nf.odin.s"
    move "%%~nf.odin.s" "%ODINASM%\"
)
echo Compiling Odin assembly...
for %%f in (%ODINASM%\*.odin.s) do (
    echo  - %%f
    arm-none-eabi-gcc -c "%%f" -o "%BUILD%\%%~nf.o" ^
        -march=armv6k -mtune=mpcore -mfloat-abi=hard -mtp=soft
    if errorlevel 1 goto :fail
    REM Odin calls libm/libgcc float helpers soft-float style; devkitARM's are
    REM hard-float. Rename them to the o3dx_* wrappers in o3dx\libm\bridge.c.
    REM Weak, since Odin defines a few of them itself on freestanding (fmaf, floorf: nightly
    REM of 2026-12), in software: the wrappers, which use the FPU, have to be the ones that win.
    REM Only those by name: weakening all would also let a wrapper that is missing link, as a jump to 0.
    arm-none-eabi-objcopy --weaken-symbols="%LIB%\libm\weaken.syms" --redefine-syms="%LIB%\libm\redefine.syms" "%BUILD%\%%~nf.o"
    if errorlevel 1 goto :fail
)
:: ---------------------------------------------------------------
:: Compile main.c entry shim
:: ---------------------------------------------------------------
echo.
echo Compiling main.c...
arm-none-eabi-gcc -c main.c -o "%BUILD%\main.o" ^
    -march=armv6k -mtune=mpcore -mfloat-abi=hard -mtp=soft ^
    -I"%DEVKITPRO%\libctru\include" -D__3DS__
if errorlevel 1 goto :fail
:: ---------------------------------------------------------------
:: Compile shared library ABI bridges
:: ---------------------------------------------------------------
echo.
echo Compiling lib bridges...
arm-none-eabi-gcc -c "%LIB%\ctru\bridge.c" -o "%BUILD%\ctru_bridge.o" ^
    -march=armv6k -mtune=mpcore -mfloat-abi=hard -mtp=soft ^
    -I"%DEVKITPRO%\libctru\include" -D__3DS__
if errorlevel 1 goto :fail
arm-none-eabi-gcc -c "%LIB%\c3d\bridge.c" -o "%BUILD%\c3d_bridge.o" ^
    -march=armv6k -mtune=mpcore -mfloat-abi=hard -mtp=soft ^
    -I"%DEVKITPRO%\libctru\include" -D__3DS__
if errorlevel 1 goto :fail
arm-none-eabi-gcc -c "%LIB%\libm\bridge.c" -o "%BUILD%\libm_bridge.o" ^
    -march=armv6k -mtune=mpcore -mfloat-abi=hard -mtp=soft -O2
if errorlevel 1 goto :fail
:: ---------------------------------------------------------------
:: Compile stb_vorbis, which reads OGG, from the source Odin ships it as
:: ---------------------------------------------------------------
for /f "delims=" %%r in ('odin root') do set "ODIN_FOLDER=%%r"
arm-none-eabi-gcc -c "%ODIN_FOLDER%vendor\stb\src\stb_vorbis.c" -o "%BUILD%\stb_vorbis.o" ^
    -march=armv6k -mtune=mpcore -mfloat-abi=hard -mtp=soft -O2 -w
if errorlevel 1 goto :fail
:: ---------------------------------------------------------------
:: Box3D, for a game that calls it and no other: its functions are named in the assembly then.
:: tools\build_box3d.ps1 makes the library the first time
:: ---------------------------------------------------------------
set BOX3D=
findstr /m /c:"b3CreateWorld" "%ODINASM%\*.odin.s" >nul 2>nul
if not errorlevel 1 (
    pwsh -NoProfile -File tools\build_box3d.ps1 -Target 3ds
    if errorlevel 1 goto :fail
    set BOX3D=native\3ds\libbox3d.a -Wl,--no-enum-size-warning
)
:: ---------------------------------------------------------------
:: Collect all object files and link ELF
:: ---------------------------------------------------------------
set OBJ=
for %%f in (%BUILD%\*.o) do set OBJ=!OBJ! %%f
echo.
echo Linking ELF...
arm-none-eabi-gcc -o "app.elf" %OBJ% %BOX3D% ^
    -L"%DEVKITPRO%\libctru\lib" ^
    -lcitro3d -lctru -lm ^
    -specs=3dsx.specs ^
    -march=armv6k -mtune=mpcore -mfloat-abi=hard -mtp=soft
if errorlevel 1 goto :fail
:: ---------------------------------------------------------------
:: Generate SMDH metadata (app name, description, author, icon)
:: Use assets\icon.png (48x48) if present, otherwise the default.
:: ---------------------------------------------------------------
echo.
echo Generating SMDH...
if exist "assets\icon.png" (
    echo  - Using assets\icon.png
    smdhtool --create "%TARGET%" "%TARGET%" "AuthorName" "assets\icon.png" "%TARGET%.smdh"
) else (
    echo  - No assets\icon.png found, using default icon
    smdhtool --create "%TARGET%" "%TARGET%" "AuthorName" "%DEVKITPRO%\libctru\default_icon.png" "%TARGET%.smdh"
)
if errorlevel 1 goto :fail
:: ---------------------------------------------------------------
:: Package ELF + romfs + SMDH → final .3dsx
:: ---------------------------------------------------------------
echo.
echo Creating 3DSX...
3dsxtool "app.elf" "app.3dsx" --smdh="%TARGET%.smdh" --romfs="%ROMFS%"
echo.
echo Build complete: app.3dsx
exit /b 0
:: ---------------------------------------------------------------
:: Copies one images folder into the stage, over what is there. A .meta describes the
:: picture beside it, so an image that replaces a staged one takes the staged .meta out
:: first: the 3DS's own smaller copy read with the PC's .meta gets the wrong ppu and grid.
:: Its own .meta, when it has one, comes in with it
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
:: Copies the game's shader files (<name>.3ds.shbin, .tev and .refl) out of one folder into
:: romfs\shaders, where load_shader reads them at run time. A later folder's shader of the
:: same name replaces an earlier one's, as images do
:: ---------------------------------------------------------------
:copy_game_shaders
if not exist "%~1" exit /b 0
echo Copying game shaders from %~1...
for %%e in (shbin tev refl) do (
    for %%f in ("%~1\*.3ds.%%e") do (
        echo  - %%~nxf
        copy /Y "%%f" "%ROMFS%\shaders\%%~nxf" >nul
    )
)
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
    "%MODELPACK%" "%%~m" "%MODELOUT%" "%STAGE%\images" 22
    if errorlevel 1 exit /b 1
)
exit /b 0
:: ---------------------------------------------------------------
:: Matchbox: copies one levels folder's level files into %~2, subfolders kept, over what is
:: there. .level as well as .json: Stargate still opens levels saved before the change to .json
:: ---------------------------------------------------------------
:copy_levels
if not exist "%~1" exit /b 0
for %%e in (json level) do xcopy /S /Y "%~1\*.%%e" "%~2\" >nul 2>nul
exit /b 0
:: ---------------------------------------------------------------
:: Matchbox: copies one data folder into %~2, every file and subfolder, over what is there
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
