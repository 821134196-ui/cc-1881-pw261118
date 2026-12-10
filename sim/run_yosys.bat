@echo off
setlocal
rem Synthesize with Yosys and assert that no latches are inferred.
rem Requires yosys on PATH; run from the repository root.

set ROOT=%~dp0..

where yosys >nul 2>nul
if errorlevel 1 (
    echo ERROR: yosys not found on PATH.
    exit /b 1
)

yosys -p "read_verilog %ROOT%\rtl\crc8_smbus.v %ROOT%\rtl\crc16_ibm3740.v %ROOT%\rtl\serial_frame_rx.v; hierarchy -top serial_frame_rx; proc; opt; check; select -assert-none t:$_DLATCH* t:$dlatch*; synth -top serial_frame_rx; select -assert-none t:$_DLATCH* t:$dlatch*; stat"
if errorlevel 1 (
    echo ERROR: synthesis or latch assertion failed.
    exit /b 1
)

echo Yosys synthesis OK, no latches.
exit /b 0
