@echo off
title Win SMB Sharing Manager
:: Auto-elevate to Administrator (UAC) if not already running elevated
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Requesting Administrator privileges...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Setup-Sharing.ps1"
if %errorlevel% neq 0 (
    echo.
    echo [ERROR] Skrip berhenti dengan kode error %errorlevel%.
    pause
)
