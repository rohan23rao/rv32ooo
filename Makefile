# Forwards every target to sim/Makefile.
T := all lint build unit directed riscv-tests traps random quick test bench mutate formal waves \
     clean help
.PHONY: $(T)
$(T):
	@$(MAKE) --no-print-directory -C sim $@
