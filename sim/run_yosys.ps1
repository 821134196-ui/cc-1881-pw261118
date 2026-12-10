# Synthesize with Yosys and assert that no latches are inferred.
# Requires yosys on PATH. Run from the repository root.

$ErrorActionPreference = 'Stop'
$root = Join-Path $PSScriptRoot '..'

if (-not (Get-Command yosys -ErrorAction SilentlyContinue)) {
    Write-Error 'yosys not found on PATH.'
}

$src = @(
    (Join-Path $root 'rtl\crc8_smbus.v'),
    (Join-Path $root 'rtl\crc16_ibm3740.v'),
    (Join-Path $root 'rtl\serial_frame_rx.v')
) -join ' '

$script = "read_verilog $src; hierarchy -top serial_frame_rx; proc; opt; check; " +
          "select -assert-none t:`$_DLATCH* t:`$dlatch*; " +
          "synth -top serial_frame_rx; " +
          "select -assert-none t:`$_DLATCH* t:`$dlatch*; stat"

yosys -p $script
if ($LASTEXITCODE -ne 0) { throw 'synthesis or latch assertion failed' }

Write-Host 'Yosys synthesis OK, no latches.'
