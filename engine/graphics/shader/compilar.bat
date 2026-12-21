@echo off
setlocal

if not defined VULKAN_SDK (
    echo warning: VULKAN_SDK is not set, relying on glslc in PATH
) else (
    set "PATH=%VULKAN_SDK%\Bin;%PATH%"
)

cd /d "%~dp0..\..\.."
odin run tools/shader_build -collection:engine=engine -- %*
exit /b %ERRORLEVEL%
