@echo off
setlocal enabledelayedexpansion
:: ---------------------------------------------------------------
:: Builds an .apk for Android (arm64) from a Matchbox game.
::
:: android_build.bat examples\handheld-boot            -> handheldboot.apk
:: android_build.bat examples\handheld-boot install    also installs it on the phone adb
::                                                      is connected to and starts it
::
:: The package is org.matchbox.<folder name without dashes>, so each example is its own
:: app on the phone and installing one never replaces another.
:: ---------------------------------------------------------------
if "%~1"=="" (
    echo usage: android_build.bat ^<game folder^> [install]
    exit /b 1
)
for %%I in ("%~1") do (
    set "GAME_DIR=%%~fI"
    set "NAME=%%~nxI"
)
set NAME=%NAME:-=%
set PACKAGE=org.matchbox.%NAME%
:: ---------------------------------------------------------------
:: The NDK and SDK, set here rather than taken from the environment: this machine's
:: ODIN_ANDROID_NDK and ODIN_ANDROID_SDK point at an older NDK (r27d) and build-tools 34,
:: whose zipalign has no -P for odin bundle android. NRI's libraries (matchbox\nri\lib\android)
:: were built with r29. The SDK needs platform-tools, build-tools and a platform; odin bundle
:: android signs with %USERPROFILE%\.android\debug.keystore, which needs a JDK.
:: ---------------------------------------------------------------
set ODIN_ANDROID_NDK=C:\Users\King-\other-tools\android\android-ndk-r29
set ODIN_ANDROID_SDK=C:\Users\King-\other-tools\android\sdk
set ADB=%ODIN_ANDROID_SDK%\platform-tools\adb.exe
:: ---------------------------------------------------------------
:: build\android is what odin bundle android packs: the manifest, lib\arm64-v8a\ and assets\
:: ---------------------------------------------------------------
set APP=build\android
if exist %APP% rd /s /q %APP%
mkdir %APP%\lib\arm64-v8a
:: The shared assets, and assets\android for Android's own; the other targets' folders stay
:: out of the APK. core:os reads them back under /android_asset (matchbox_info.odin)
if exist assets (
    robocopy assets %APP%\assets /E /NFL /NDL /NJH /NJS /XD "%CD%\assets\pc" "%CD%\assets\3ds" "%CD%\assets\vita" >nul
    if errorlevel 8 (
        echo copying the assets failed
        exit /b 1
    )
)
:: OdinActivity is Odin's NativeActivity; lib_name is the .so below. configChanges keeps a
:: turned phone or a plugged-in keyboard from restarting the activity: the window is
:: resized instead, which Matchbox follows. VIBRATE is for set_gamepad_rumble: a pad's vibrator
:: answers only an app holding it, and Android grants it at install without asking
(
echo ^<?xml version="1.0" encoding="utf-8"?^>
echo ^<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="%PACKAGE%"^>
echo 	^<uses-permission android:name="android.permission.VIBRATE"/^>
echo 	^<application android:label="Matchbox %NAME%" android:hasCode="true"^>
echo 		^<activity
echo 			android:name="org.odin_lang.OdinActivity"
echo 			android:exported="true"
echo 			android:configChanges="orientation|screenSize|screenLayout|smallestScreenSize|keyboard|keyboardHidden|navigation|density|uiMode"^>
echo 			^<meta-data android:name="android.app.lib_name" android:value="game"/^>
echo 			^<intent-filter^>
echo 				^<action android:name="android.intent.action.MAIN"/^>
echo 				^<category android:name="android.intent.category.LAUNCHER"/^>
echo 			^</intent-filter^>
echo 		^</activity^>
echo 	^</application^>
echo ^</manifest^>
) > %APP%\AndroidManifest.xml
:: ---------------------------------------------------------------
:: Odin builds Android code only as a shared library. --no-undefined makes a missing
:: symbol (an NRI one, say) a link error here rather than a crash on the phone
:: ---------------------------------------------------------------
:: Box3D, for a game that imports it and no other. Odin's bindings look for a library in Odin's own folder, which has none for
:: Android, and stop the build; BOX3D_SHARED makes them ask the linker for "box3d" instead, which finds the static one built here
set BOX3D=
set LINK=-Wl,--no-undefined
findstr /s /m /c:"vendor:box3d" "%GAME_DIR%\*.odin" >nul 2>nul
if not errorlevel 1 (
    pwsh -NoProfile -File tools\build_box3d.ps1 -Target android
    if errorlevel 1 exit /b 1
    set BOX3D=-define:BOX3D_SHARED=true
    set "LINK=!LINK! -L%CD:\=/%/native/android"
)
odin build "%GAME_DIR%" %BOX3D% -target:linux_arm64 -subtarget:android -minimum-os-version:29 -build-mode:shared -out:%APP%\lib\arm64-v8a\libgame.so -extra-linker-flags:"%LINK%"
if errorlevel 1 exit /b 1
odin bundle android %APP% -minimum-os-version:29 -out:%NAME%.apk
if errorlevel 1 exit /b 1
echo built %NAME%.apk (%PACKAGE%)

if /i not "%~2"=="install" exit /b 0
"%ADB%" install -r %NAME%.apk
if errorlevel 1 exit /b 1
"%ADB%" shell am start -n %PACKAGE%/org.odin_lang.OdinActivity
echo The log: "%ADB%" shell cat /sdcard/Android/data/%PACKAGE%/files/matchbox_log.txt
