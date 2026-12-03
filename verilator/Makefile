# Verilator simulator for the P2000T core. Needs Verilator 5.x and zlib.
#   make            obj_dir/Vp2000t_sim (clk = clk_sys 60 MHz, hardware clock enables)
#   make vcd        obj_vcd/Vp2000t_sim (--vcd support)
#   make test       regression (tests/run_tests.sh)
#   make clean
RTL  = ../rtl
TOP  = p2000t_sim
MDIR ?= obj_dir
EXE  = $(MDIR)/V$(TOP)

V_SRC = sim.vlt $(TOP).sv \
	$(RTL)/dpram.sv $(RTL)/p2000t.sv $(RTL)/p2000_clocks.sv $(RTL)/p2000_video.sv $(RTL)/p2000m_video.sv $(RTL)/saa5050.sv \
	$(RTL)/p2000_mdcr.sv $(RTL)/p2000_ctc.sv $(RTL)/p2000_fdc.sv $(RTL)/p2000_ramdisk.sv $(RTL)/p2000_serial_split.sv $(RTL)/p2000_tape_overlay.sv $(RTL)/p2000_keyboard.sv $(RTL)/t80sv/t80sv_all.sv

V_FLAGS = --cc --exe --build -j 0 --top-module $(TOP) --no-timing -Wno-fatal -Wno-lint -Wno-style \
	--x-assign fast --x-initial fast --noassert -O3 +incdir+$(RTL) \
	-CFLAGS "-O2 -std=c++17" -LDFLAGS "-lz"

.PHONY: all vcd test clean
all: $(EXE)

$(EXE): $(V_SRC) sim_main.cpp Makefile
	verilator $(V_FLAGS) --Mdir $(MDIR) $(V_SRC) sim_main.cpp

vcd: obj_vcd/V$(TOP)
obj_vcd/V$(TOP): $(V_SRC) sim_main.cpp Makefile
	verilator $(V_FLAGS) --trace --Mdir obj_vcd $(V_SRC) sim_main.cpp

test: all
	mkdir -p tests/out && ./tests/run_tests.sh | tee tests/out/summary.txt; ! grep -q "^FAIL\|^RUNERR" tests/out/summary.txt

clean:
	rm -rf obj_dir obj_vcd out tests/out
