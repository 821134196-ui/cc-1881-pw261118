@echo off
setlocal
rem Run the self-checking testbench with Icarus Verilog.
rem Requires iverilog and vvp on PATH; run from the repository root.

set ROOT=%~dp0..
if not exist "%ROOT%\sim\build" mkdir "%ROOT%\sim\build"

where iverilog >nul 2>nul
if errorlevel 1 (
    echo ERROR: iverilog not found on PATH.
    exit /b 1
)

iverilog -g2012 -Wall -s tb_serial_frame_rx -o "%ROOT%\sim\build\tb.vvp" ^
    "%ROOT%\rtl\crc8_smbus.v" ^
    "%ROOT%\rtl\crc16_ibm3740.v" ^
    "%ROOT%\rtl\serial_frame_rx.v" ^
    "%ROOT%\tb\tb_serial_frame_rx.v"
if errorlevel 1 (
    echo ERROR: compilation failed.
    exit /b 1
)

vvp "%ROOT%\sim\build\tb.vvp"
exit /b %errorlevel%
