@echo off
rem Removes TradeRelay from every MetaTrader 5 terminal on this PC
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" -Uninstall %*
pause
