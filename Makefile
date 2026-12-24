# Forwards every target to sim/Makefile.
.PHONY: all
all:
	@$(MAKE) --no-print-directory -C sim $@
%:
	@$(MAKE) --no-print-directory -C sim $@
