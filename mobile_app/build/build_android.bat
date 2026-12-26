@echo off
setlocal
set REPO_ROOT=%~dp0..\..
set MOBILE_APP=%REPO_ROOT%\mobile_app
set PYTHON_APP=%MOBILE_APP%\python
set FLUTTER_APP=%MOBILE_APP%\flutter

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

dart run serious_python:main package ../python -p Android ^
  --exclude .venv_mobile --exclude _p0_test_data ^
  --exclude mobile_adapter/__pycache__ --exclude _core/__pycache__ ^
  -r -r -r ../python/requirements_mobile.txt || exit /b 1
flutter build apk --debug || exit /b 1
echo APK: %FLUTTER_APP%\build\app\outputs\flutter-apk\app-debug.apk
endlocal
