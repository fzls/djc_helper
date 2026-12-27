@echo off
setlocal enabledelayedexpansion
set REPO_ROOT=%~dp0..\..
set MOBILE_APP=%REPO_ROOT%\mobile_app
set PYTHON_APP=%MOBILE_APP%\python
set FLUTTER_APP=%MOBILE_APP%\flutter

set MODE=debug
if "%~1"=="--release" set MODE=release
if "%~1"=="--debug" set MODE=debug
if "%~1"=="--help" goto :usage
if "%~1"=="-h" goto :usage
if not "%~1"=="" if not "%~1"=="--release" if not "%~1"=="--debug" (
  echo Unknown option: %~1 ^(supported: --debug / --release^)
  exit /b 1
)

if /i not "%MODE%"=="release" goto :after_resolve_signing
set "SIGNING_ENV_FILE=%TEMP%\djc_signing_env_%RANDOM%.txt"
python "%MOBILE_APP%\build\resolve_android_signing.py" > "%SIGNING_ENV_FILE%"
if errorlevel 1 goto :missing_signing
for /f "usebackq tokens=1,* delims==" %%a in ("%SIGNING_ENV_FILE%") do set "%%a=%%b"
del "%SIGNING_ENV_FILE%" >nul 2>&1
:after_resolve_signing

python "%MOBILE_APP%\build\sync_core.py" || exit /b 1
if not exist "%FLUTTER_APP%\assets" mkdir "%FLUTTER_APP%\assets"
copy /Y "%PYTHON_APP%\_core\config.mobile.template.toml" "%FLUTTER_APP%\assets\config.mobile.template.toml" >nul

cd /d "%FLUTTER_APP%"
set SERIOUS_PYTHON_VERSION=3.12
set SERIOUS_PYTHON_SITE_PACKAGES=%CD%\build\site-packages
set SERIOUS_PYTHON_APP=%CD%\build\serious_app
if exist "%USERPROFILE%\.flet\cache\python-build\v3.12.16" if exist "%USERPROFILE%\.flet\cache\dart-bridge\v1.12.0" (
  set SERIOUS_PYTHON_BUILD_DIST=%USERPROFILE%\.flet\cache\python-build\v3.12.16
  set SERIOUS_PYTHON_DART_BRIDGE_DIST=%USERPROFILE%\.flet\cache\dart-bridge\v1.12.0
)

call flutter pub get || exit /b 1
call dart run serious_python:main package ../python -p Android ^
  --exclude .venv_mobile --exclude _p0_test_data ^
  --exclude mobile_adapter/__pycache__ --exclude _core/__pycache__ ^
  -r -r -r ../python/requirements_mobile.txt || exit /b 1

if /i "%MODE%"=="release" goto :build_release

call flutter build apk --debug || exit /b 1
echo APK: %FLUTTER_APP%\build\app\outputs\flutter-apk\app-debug.apk
endlocal
exit /b 0

:build_release
set APP_VERSION=
set APP_BUILD_NUMBER=
for /f "tokens=1,2" %%a in ('python "%MOBILE_APP%\build\get_app_version.py"') do (
  set APP_VERSION=%%a
  set APP_BUILD_NUMBER=%%b
)
if "%APP_VERSION%"=="" (
  echo Failed to parse version.py
  exit /b 1
)

echo Building Android release APK: version=%APP_VERSION% buildNumber=%APP_BUILD_NUMBER% ^(arm64-v8a only^)
call flutter build apk --release --target-platform android-arm64 --build-name %APP_VERSION% --build-number %APP_BUILD_NUMBER% || exit /b 1

set OUT_DIR=%FLUTTER_APP%\build\app\outputs\flutter-apk
copy /Y "%OUT_DIR%\app-release.apk" "%OUT_DIR%\djc_helper_mobile.apk" >nul || exit /b 1
copy /Y "%OUT_DIR%\app-release.apk" "%OUT_DIR%\DNF蚊子腿小助手_Android_v%APP_VERSION%_by风之凌殇.apk" >nul || exit /b 1
echo Release APK: %OUT_DIR%\djc_helper_mobile.apk
echo alist-named copy: %OUT_DIR%\DNF蚊子腿小助手_Android_v%APP_VERSION%_by风之凌殇.apk
endlocal
exit /b 0

:missing_signing
echo [ERROR] Android release signing config not found.
echo Configure one of the following ^(never commit secrets^):
echo   1^) Keep signing data in djc_helper_backend\android_signing\ ^(default^), or set DJC_HELPER_BACKEND_DIR to the backend repo
echo   2^) Create mobile_app\flutter\android\key.properties with storeFile/storePassword/keyAlias/keyPassword
echo   3^) Or set env vars ANDROID_KEYSTORE_PATH / ANDROID_KEYSTORE_PASSWORD / ANDROID_KEY_ALIAS / ANDROID_KEY_PASSWORD
endlocal
exit /b 1

:usage
echo Usage: build_android.bat [--debug ^| --release]
endlocal
exit /b 0
