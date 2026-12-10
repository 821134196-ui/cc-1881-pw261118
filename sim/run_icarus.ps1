# Run the self-checking testbench with Icarus Verilog.
# Requires iverilog and vvp on PATH. Run from the repository root.

$ErrorActionPreference = 'Stop'
$root = Join-Path $PSScriptRoot '..'
$build = Join-Path $root 'sim\build'
New-Item -ItemType Directory -Force -Path $build | Out-Null

if (-not (Get-Command iverilog -ErrorAction SilentlyContinue)) {
    Write-Error 'iverilog not found on PATH.'
}

$out = Join-Path $build 'tb.vvp'
iverilog -g2012 -Wall -s tb_serial_frame_rx -o $out `
    (Join-Path $root 'rtl\crc8_smbus.v') `
    (Join-Path $root 'rtl\crc16_ibm3740.v') `
    (Join-Path $root 'rtl\serial_frame_rx.v') `
    (Join-Path $root 'tb\tb_serial_frame_rx.v')
if ($LASTEXITCODE -ne 0) { throw 'compilation failed' }

vvp $out
if ($LASTEXITCODE -ne 0) { throw 'simulation failed' }
