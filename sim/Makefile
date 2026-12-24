# Lint, build, test, benchmark and mutation targets. The repo-root Makefile
# forwards here.

SHELL      := /bin/bash
ROOT       := $(abspath $(CURDIR)/..)
RTL_DIR    := $(ROOT)/rtl
TB_DIR     := $(ROOT)/tb
SCRIPTS    := $(ROOT)/scripts
BUILD      := $(ROOT)/build
PYTHON     ?= python3
JOBS       ?= $(shell nproc)

# Verilator 5.036 or later. SPIKE is the install prefix of riscv-isa-sim.
VERILATOR  ?= $(shell test -x /opt/tools/oss-cad-suite/bin/verilator \
                && echo /opt/tools/oss-cad-suite/bin/verilator || echo verilator)
SPIKE      ?= /opt/spike

# Package first, then leaves, then the top.
RTL_SRCS := \
	$(RTL_DIR)/pkg/ooo_pkg.sv \
	$(RTL_DIR)/lib/sram_1rw.sv \
	$(RTL_DIR)/frontend/bpred.sv \
	$(RTL_DIR)/frontend/ras.sv \
	$(RTL_DIR)/frontend/fetch_buffer.sv \
	$(RTL_DIR)/frontend/fetch.sv \
	$(RTL_DIR)/frontend/decode.sv \
	$(RTL_DIR)/frontend/frontend.sv \
	$(RTL_DIR)/rename/free_list.sv \
	$(RTL_DIR)/rename/map_table.sv \
	$(RTL_DIR)/rename/busy_table.sv \
	$(RTL_DIR)/rename/branch_ckpt.sv \
	$(RTL_DIR)/rename/rename.sv \
	$(RTL_DIR)/issue/issue_queue.sv \
	$(RTL_DIR)/exec/alu.sv \
	$(RTL_DIR)/exec/branch_unit.sv \
	$(RTL_DIR)/exec/mul.sv \
	$(RTL_DIR)/exec/div.sv \
	$(RTL_DIR)/exec/regfile.sv \
	$(RTL_DIR)/exec/execute.sv \
	$(RTL_DIR)/lsu/lsu.sv \
	$(RTL_DIR)/commit/rob.sv \
	$(RTL_DIR)/commit/csr.sv \
	$(RTL_DIR)/mem/icache.sv \
	$(RTL_DIR)/mem/dcache.sv \
	$(RTL_DIR)/mem/mem_arb.sv \
	$(RTL_DIR)/top/ooo_core.sv \
	$(RTL_DIR)/top/ooo_top.sv

TB_SRCS := $(TB_DIR)/harness/coverage.sv $(TB_DIR)/harness/monitor.sv \
	$(TB_DIR)/harness/stats.sv $(TB_DIR)/harness/ooo_tb.sv

# ---- configurations ----
# default   the sizes in ooo_pkg.sv
# inorder   the same, issuing strictly in order
# tiny      full and empty all the time: 8-entry ROB, 34 registers, one
#           checkpoint, two-entry queues
CONFIGS     := default inorder tiny
DEF_default :=
DEF_inorder := +define+OOO_IN_ORDER=1
DEF_tiny    := +define+OOO_ROB=8 +define+OOO_NPHYS=34 +define+OOO_CKPT=1 \
	+define+OOO_IQ=2 +define+OOO_LQ=2 +define+OOO_SQ=2
CFG         ?= default

.PHONY: all lint lint-rtl lint-style lint-configs lint-synth build $(CONFIGS:%=build-%) \
	build-trace riscv-tests traps directed unit random test quick bench mutate formal waves \
	print-rtl-srcs clean help

all: lint test

# ---- lint ----
LINT_FLAGS := --lint-only -Wall --timing --top-module ooo_top
WAIVERS    := $(ROOT)/lint/waivers.vlt

lint: lint-style lint-rtl lint-configs lint-synth

lint-style:
	@$(SCRIPTS)/check_style.sh $(RTL_DIR)
lint-rtl:
	@$(VERILATOR) $(LINT_FLAGS) $(WAIVERS) $(RTL_SRCS) && echo "lint: clean"
lint-configs:
	@$(VERILATOR) $(LINT_FLAGS) $(DEF_inorder) $(WAIVERS) $(RTL_SRCS) && echo "lint, in-order: clean"
	@$(VERILATOR) $(LINT_FLAGS) $(DEF_tiny) $(WAIVERS) $(RTL_SRCS) && echo "lint, tiny: clean"
lint-synth:
	@$(VERILATOR) $(LINT_FLAGS) -DSYNTHESIS $(WAIVERS) $(RTL_SRCS) && echo "lint, SYNTHESIS: clean"

# ---- simulator ----
VFLAGS := --cc --exe --build -j $(JOBS) --assert -O3 \
	--x-assign unique --x-initial unique \
	-Wno-fatal -Wno-lint -Wno-style -Wno-SYNCASYNCNET --top-module ooo_tb
VCFLAGS  := -std=c++20 -O2 -I$(SPIKE)/include -I$(SPIKE)/include/softfloat -iquote$(SPIKE)/include/riscv
VLDFLAGS := -L$(SPIKE)/lib -Wl,-rpath,$(SPIKE)/lib -lriscv

define build_rule
build-$(1): $(BUILD)/$(1)/Vooo_tb
$(BUILD)/$(1)/Vooo_tb: $(RTL_SRCS) $(TB_SRCS) $(TB_DIR)/harness/ooo_tb.cpp Makefile
	@mkdir -p $(BUILD)/$(1)
	@$(VERILATOR) $(VFLAGS) $(DEF_$(1)) $(XDEF) --Mdir $(BUILD)/$(1) \
	  -CFLAGS "$(VCFLAGS)" -LDFLAGS "$(VLDFLAGS)" \
	  $(RTL_SRCS) $(TB_SRCS) $(TB_DIR)/harness/ooo_tb.cpp > $(BUILD)/$(1).log 2>&1 \
	  || { tail -40 $(BUILD)/$(1).log; exit 1; }
	@touch $$@
endef
$(foreach c,$(CONFIGS),$(eval $(call build_rule,$(c))))
build: $(CONFIGS:%=build-%)

# with waveforms: slower, only for `make waves`
build-trace:
	@mkdir -p $(BUILD)/trace_$(CFG)
	@$(VERILATOR) $(VFLAGS) --trace-fst --trace-structs --trace-max-array 256 $(DEF_$(CFG)) --Mdir $(BUILD)/trace_$(CFG) \
	  -CFLAGS "$(VCFLAGS)" -LDFLAGS "$(VLDFLAGS)" \
	  $(RTL_SRCS) $(TB_SRCS) $(TB_DIR)/harness/ooo_tb.cpp > $(BUILD)/trace.log 2>&1 \
	  || { tail -40 $(BUILD)/trace.log; exit 1; }

RUN := cd $(ROOT) && JOBS=$(JOBS) $(PYTHON)

# ---- tests ----
# quick   before every RTL commit, about two minutes
# test    everything, before results are written
riscv-tests: build
	@$(RUN) scripts/run_tests.py --suite isa
traps: build
	@$(RUN) scripts/run_tests.py --suite traps
directed: build
	@$(RUN) scripts/run_tests.py
unit:
	@$(RUN) scripts/run_unit.py
RANDOM_COUNT ?= 1000
RANDOM_SEED  ?= 1
random: build
	@$(RUN) scripts/run_random.py --cfg default,inorder,tiny --count $(RANDOM_COUNT) --seed $(RANDOM_SEED)
quick: lint build unit directed
	@$(RUN) scripts/run_random.py --cfg default,inorder,tiny --count 100 --no-cov
test: lint build unit directed random
bench: build
	@$(RUN) scripts/bench.py $(if $(V),--out results/$(V)/bench.json)
mutate:
	@$(RUN) scripts/mutate.py
formal:
	@$(RUN) scripts/run_formal.py
# one program with waveforms: make waves ELF=build/programs/traps-basic.elf
waves: build-trace
	@$(BUILD)/trace_$(CFG)/Vooo_tb --elf $(abspath $(ELF)) --trace $(BUILD)/waves.fst --log
help:
	@echo "lint  build  unit  directed (riscv-tests, traps)  random  quick  test"
	@echo "mutate  formal  bench [V=v1]  waves ELF=...  clean"
	@echo "configurations: default, inorder, tiny"

print-rtl-srcs:
	@for f in $(RTL_SRCS); do echo $$f; done

clean:
	rm -rf $(BUILD)
	find $(TB_DIR) -name __pycache__ -type d -exec rm -rf {} +
