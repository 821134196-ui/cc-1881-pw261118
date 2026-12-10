IVERILOG ?= iverilog
VVP      ?= vvp
YOSYS    ?= yosys

RTL = rtl/crc8_smbus.v rtl/crc16_ibm3740.v rtl/serial_frame_rx.v
TB  = tb/tb_serial_frame_rx.v
BUILD = sim/build

.PHONY: all test synth clean

all: test

$(BUILD)/tb.vvp: $(RTL) $(TB)
	mkdir -p $(BUILD)
	$(IVERILOG) -g2012 -Wall -s tb_serial_frame_rx -o $@ $(RTL) $(TB)

test: $(BUILD)/tb.vvp
	$(VVP) $(BUILD)/tb.vvp

synth:
	$(YOSYS) -p "read_verilog $(RTL); hierarchy -top serial_frame_rx; proc; opt; check; select -assert-none t:\$$_DLATCH* t:\$$dlatch*; synth -top serial_frame_rx; select -assert-none t:\$$_DLATCH* t:\$$dlatch*; stat"

clean:
	rm -rf $(BUILD)
