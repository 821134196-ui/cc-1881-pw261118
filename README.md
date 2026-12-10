# serial_frame_rx — framed byte-serial receiver

Synthesizable Verilog-2001/2012 receiver that captures framed byte streams,
validates two CRC variants, and reports one result per frame through a
two-entry result queue (`out_*`, `out_valid`/`out_ready`).  Includes a
self-checking testbench, Yosys synthesis, and Windows batch/PowerShell
scripts.

## Files

```
rtl/crc8_smbus.v        CRC-8/SMBUS  (poly 0x07, init 0x00, no reflection)
rtl/crc16_ibm3740.v     CRC-16/IBM-3740 aka CCITT-FALSE
                        (poly 0x1021, init 0xFFFF, no reflection)
rtl/serial_frame_rx.v   receiver, FSM, payload buffer, 2-entry result queue
tb/tb_serial_frame_rx.v self-checking testbench
sim/run_icarus.bat      iverilog + vvp on Windows
sim/run_yosys.bat       Yosys synthesis + latch assertion
sim/run_icarus.ps1      same via PowerShell (fallback)
sim/run_yosys.ps1
Makefile                Linux/macOS equivalents (iverilog, yosys)
```

## Wire format

```
SOF(0xA5)  SEQ  TYPE  LEN  PAYLOAD[0..LEN-1]  CRC  EOF(0x5A)
```

* `TYPE` = `0x01` (A) or `0x02` (B).
* `LEN` = 0..64.
* `CRC` = A: one byte, CRC-8/SMBUS.
          B: two bytes, CRC-16/IBM-3740, **low byte first**.
* Both CRCs are computed over `TYPE`, `LEN`, `PAYLOAD` in that order only.
  SEQ, SOF, EOF and the CRC bytes themselves are excluded.
* `SEQ` is a per-frame sequence number returned as `out_seq`.

`SOF` (0xA5) is reserved: it is the resynchronisation marker and must not
appear in SEQ/TYPE/LEN/PAYLOAD/CRC.  `EOF` (0x5A) is only checked at its own
position, so 0x5A is allowed as payload/CRC data.

## Behaviour

* **Idle vs. zero.** `in_valid = 0` is an idle byte slot.  It is never
  interpreted as a received `0x00`; the frame simply pauses.  A real `0x00`
  with `in_valid = 1` is stored as payload.
* **Per-byte flow control.** The receiver accepts at most one byte per
  clock (`in_ready` high).  A stalled `in_ready` must hold the source byte.
* **Two in-flight frames.** A 2-entry result queue holds up to two full
  completed frames (64-byte payload + header each).  While the downstream
  stalls one result, the next frame is still received.  `in_ready` drops
  only when both result slots are occupied and none is consumed that cycle.
* **Truncation and resync.** A `SOF` seen inside a frame reports the frame
  in flight as `ERR_TRUNC` and starts the new frame on the very next byte
  slot.  Resynchronisation is local: the result queue is never flushed.
* **Error attribution.** For every result, `out_seq` is the sequence number
  of the frame that produced it — for a truncated frame, the *old* frame's
  number.  `out_len` counts stored payload bytes; bytes beyond it are stale.
  A frame cut before its SEQ byte was received has no reportable number and
  is silently replaced.

### Error codes (`out_err`)

| value | name      | meaning                                           |
|-------|-----------|---------------------------------------------------|
| 0     | ERR_NONE  | good frame                                        |
| 1     | ERR_TRUNC | frame cut short by a new SOF                      |
| 2     | ERR_CRC   | CRC mismatch (A or B)                             |
| 3     | ERR_EOF   | post-CRC byte was not 0x5A                        |
| 4     | ERR_TYPE  | TYPE neither 0x01 nor 0x02; `out_type` = bad byte |
| 5     | ERR_LEN   | LEN > 64; no payload stored (`out_len` = 0)       |

## Interface

```verilog
module serial_frame_rx #(
    parameter [7:0] SOF_BYTE = 8'hA5,
    parameter [7:0] EOF_BYTE = 8'h5A,
    parameter [7:0] TYPE_A   = 8'h01,
    parameter [7:0] TYPE_B   = 8'h02
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         in_valid,
    input  wire [7:0]   in_byte,
    output wire         in_ready,
    output wire         out_valid,
    input  wire         out_ready,
    output wire [7:0]   out_seq,
    output wire [7:0]   out_type,
    output wire [7:0]   out_len,
    output wire [2:0]   out_err,
    output wire [511:0] out_payload   // byte k = out_payload[8*k +: 8]
);
```

There is no reset flush signal; `rst_n` is the only reset.

## Testbench

`tb/tb_serial_frame_rx.v` builds frames at run time; it does **not** replay
a recorded capture.  Its CRC reference functions are independent bitwise
implementations.  Each sent frame is enqueued before transmission with its
expected `SEQ/TYPE/LEN/ERR/payload`, and every consumed result is compared
against the queue.

Covered scenarios:

1. Alternating A/B short frames, payload with several explicit `0x00`.
2. CRC-bad frame immediately followed by a good frame.
3. Bad EOF byte (0x00) followed by a good frame.
4. Frame truncated by a `SOF` arriving in the very next byte slot; the
   error names the old `SEQ`, and the replacing frame is received intact.
5. Invalid TYPE and LEN > 64, each followed by a good frame.
6. Idle cycles between bytes and an all-zero payload (idle ≠ 0x00).
7. `0x5A` used as ordinary payload data.
8. One result stalled while a bad frame and a good frame are received —
   the queue is not flushed and the next frame is accepted.
9. Two 64-byte frames filling both result slots with `out_ready = 0`; a
   third frame is throttled by `in_ready`, then everything drains.

The testbench's frame generator re-rolls payload byte 0 if a CRC byte would
collide with the reserved `0xA5`, because the reserved-byte contract is part
of the format.

## Running on Windows

Install [Icarus Verilog](https://bleyer.org/icarus/) and
[Yosys](https://github.com/YosysHQ/oss-cad-suite-build/releases) (or OSS CAD
Suite), and put both on `PATH`.  From the repository root:

```bat
sim\run_icarus.bat
sim\run_yosys.bat
```

`run_icarus.bat` compiles to `sim\build\tb.vvp` and runs it; the last line is
`TEST PASSED: N results checked` on success.  `run_yosys.bat` runs `proc`,
`check`, an explicit no-latch assertion, `synth -top serial_frame_rx`, and a
post-synthesis no-latch assertion.

PowerShell fallbacks:

```powershell
powershell -ExecutionPolicy Bypass -File sim\run_icarus.ps1
powershell -ExecutionPolicy Bypass -File sim\run_yosys.ps1
```

Equivalent manual commands:

```bat
iverilog -g2012 -Wall -s tb_serial_frame_rx -o sim\build\tb.vvp ^
    rtl\crc8_smbus.v rtl\crc16_ibm3740.v rtl\serial_frame_rx.v ^
    tb\tb_serial_frame_rx.v
vvp sim\build\tb.vvp

yosys -p "read_verilog rtl\crc8_smbus.v rtl\crc16_ibm3740.v rtl\serial_frame_rx.v; hierarchy -top serial_frame_rx; proc; opt; check; select -assert-none t:$_DLATCH* t:$dlatch*; synth -top serial_frame_rx; select -assert-none t:$_DLATCH* t:$dlatch*; stat"
```

## Verification status

Verified locally with:

* Icarus Verilog 11.0 — all testbench scenarios pass (30 results checked).
* Yosys 0.23 — `check` passes, synthesis completes, and both latch
  assertions hold (no `$_DLATCH*` cells).  The two 512-bit result slots map
  to flip-flops, not RAM primitives.

Mutation checks confirmed the testbench catches regressions: dropping LEN
from CRC coverage, offsetting the reported sequence number, treating an
idle cycle as a byte, ignoring result-slot back-pressure, and flushing the
queue on error each produce failures.

Not verified (tools unavailable on this machine): Verilator lint,
commercial simulators, and vendor place-and-route/timing closure.  No timing
constraints are supplied.  `make` is not installed here, so the Makefile was
verified by running its exact commands directly; the Windows `.bat`/`.ps1`
scripts are provided but could not be executed on this Linux host.
