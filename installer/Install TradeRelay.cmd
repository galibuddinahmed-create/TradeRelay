@echo off
rem Installs TradeRelay into every MetaTrader 5 terminal on this PC
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" %*
pause
