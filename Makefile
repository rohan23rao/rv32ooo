# Forwards every target to sim/Makefile.
.PHONY: all lint build riscv-tests unit random test quick bench mutate formal waves clean help
all lint build riscv-tests unit random test quick bench mutate formal waves clean help:
	@$(MAKE) --no-print-directory -C sim $@
