# Makefile
# See https://docs.cocotb.org/en/stable/quickstart.html for more info

# defaults
SIM ?= icarus
FST ?= -fst # Use more efficient FST format
TOPLEVEL_LANG ?= verilog
SRC_DIR = $(PWD)/../src
# The SRAM blackbox stub (src/RM_IHPSG13_*.v) is for synthesis only. Both
# simulations use the PDK model in models/ with FUNCTIONAL.
PROJECT_SOURCES = project.v pe_engine.v pe_core.v pe_cmp.v pe_cap.v pe_host.v pe_fifo4.v pe_mem.v
SRAM_MODELS = $(PWD)/models/RM_IHPSG13_1P_core_behavioral_bm_bist.v $(PWD)/models/RM_IHPSG13_1P_512x16_c2_bm_bist.v
COMPILE_ARGS += -DFUNCTIONAL

ifneq ($(GATES),yes)

# RTL simulation:
SIM_BUILD				= sim_build/rtl
VERILOG_SOURCES += $(addprefix $(SRC_DIR)/,$(PROJECT_SOURCES)) $(SRAM_MODELS)

else

# Gate level simulation:
SIM_BUILD				= sim_build/gl
COMPILE_ARGS    += -DGL_TEST
COMPILE_ARGS    += -DSIM
# Cell models for the PDK in $(PDK) (the gl_test action sets it from pdk.json).
PDK ?= ihp-sg13cmos5l
PDK_CELL_PREFIX = $(patsubst ihp-%,%,$(PDK))
PDK_LIBS_REF = $(PDK_ROOT)/$(PDK)/libs.ref
VERILOG_SOURCES += $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_io/verilog/$(PDK_CELL_PREFIX)_io.v
VERILOG_SOURCES += $(wildcard $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_stdcell/verilog/$(PDK_CELL_PREFIX)_udp.v)
VERILOG_SOURCES += $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_stdcell/verilog/$(PDK_CELL_PREFIX)_stdcell.v

# this gets copied in by the GDS action workflow
VERILOG_SOURCES += $(PWD)/gate_level_netlist.v $(SRAM_MODELS)

endif

# Allow sharing configuration between design and testbench via `include`:
COMPILE_ARGS 		+= -I$(SRC_DIR)

# Include the testbench sources:
VERILOG_SOURCES += $(PWD)/tb.v
TOPLEVEL = tb

# List test modules to run, separated by commas and without the .py suffix.
# test_model reads internal RTL state (tb.user_project.core) in every cycle.
# The gate-level netlist has no such hierarchy, so GATES=yes omits test_model.
ifneq ($(GATES),yes)
COCOTB_TEST_MODULES = test_host,test_isa,test_timing,test_fw,test_onewire,test_engines,test_model
else
COCOTB_TEST_MODULES = test_host,test_isa,test_timing,test_fw,test_onewire,test_engines
endif

# include cocotb's make rules to take care of the simulator setup
include $(shell cocotb-config --makefiles)/Makefile.sim
