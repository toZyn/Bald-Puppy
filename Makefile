LUAJIT ?= luajit
PREFIX ?= $(HOME)/.local
.PHONY: test bench install
test:
	@set -e; for mode in "" -joff; do \
	  for test in test/run.lua test/core.lua test/providers.lua test/integration.lua test/session.lua test/cli.lua test/edits.lua test/http.lua test/files.lua test/terminal.lua; do \
	    $(LUAJIT) $$mode $$test; \
	  done; \
	done
bench:
	$(LUAJIT) test/bench.lua
install:
	install -d "$(DESTDIR)$(PREFIX)/lib/pi-lua" "$(DESTDIR)$(PREFIX)/bin"
	install -m 644 *.lua "$(DESTDIR)$(PREFIX)/lib/pi-lua/"
	install -d "$(DESTDIR)$(PREFIX)/lib/pi-lua/catalog"
	install -m 644 catalog/*.json "$(DESTDIR)$(PREFIX)/lib/pi-lua/catalog/"
	printf '%s\n' '#!/bin/sh' 'exec luajit "$(PREFIX)/lib/pi-lua/pi.lua" "$$@"' > "$(DESTDIR)$(PREFIX)/bin/pi-lua"
	chmod 755 "$(DESTDIR)$(PREFIX)/bin/pi-lua"
