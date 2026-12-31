LUAJIT ?= luajit
BINDIR ?= $(PREFIX)/bin
LIBDIR ?= $(PREFIX)/lib/pi-lua
PREFIX ?= $(HOME)/.local
SHELL_PATH ?= $(shell command -v sh)
LUAROCKS ?= luarocks
ROCKS_DIR = $(DESTDIR)$(LIBDIR)/rocks
CJSON_PATH = $(ROCKS_DIR)/lib/lua/5.1/?.so;;
.PHONY: check deps install uninstall
check:
	@command -v "$(LUAJIT)" >/dev/null || { echo "LuaJIT is required" >&2; exit 1; }
	@$(LUAJIT) -e 'package.path="src/?.lua;"..package.path; require("http")' 2>/dev/null || \
	  LUA_CPATH="$(CJSON_PATH)" $(LUAJIT) -e 'package.path="src/?.lua;"..package.path; require("http")' || { echo "LuaJIT cjson and libcurl are required; run make deps first" >&2; exit 1; }
	@command -v bash >/dev/null || { echo "Bash is required" >&2; exit 1; }
deps:
	@command -v "$(LUAROCKS)" >/dev/null || { echo "LuaRocks is required to install cjson" >&2; exit 1; }
	$(LUAROCKS) --lua-version=5.1 --tree="$(ROCKS_DIR)" install lua-cjson
install: check
	install -d "$(DESTDIR)$(LIBDIR)" "$(DESTDIR)$(BINDIR)"
	install -m 644 src/*.lua "$(DESTDIR)$(LIBDIR)/"
	install -d "$(DESTDIR)$(LIBDIR)/catalog"
	install -m 644 src/catalog/*.json "$(DESTDIR)$(LIBDIR)/catalog/"
	install -d "$(DESTDIR)$(LIBDIR)/examples/extensions"
	install -m 644 examples/extensions/*.lua "$(DESTDIR)$(LIBDIR)/examples/extensions/"
	printf '%s\n' '#!$(SHELL_PATH)' 'export LUA_CPATH="$(LIBDIR)/rocks/lib/lua/5.1/?.so;$${LUA_CPATH:-;}"' 'exec $(LUAJIT) "$(LIBDIR)/pi.lua" "$$@"' > "$(DESTDIR)$(BINDIR)/pi-lua"
	chmod 755 "$(DESTDIR)$(BINDIR)/pi-lua"
	ln -sf pi-lua "$(DESTDIR)$(BINDIR)/bald-puppy"

uninstall:
	rm -f "$(DESTDIR)$(BINDIR)/pi-lua" "$(DESTDIR)$(BINDIR)/bald-puppy"
	rm -rf "$(DESTDIR)$(LIBDIR)"

DEB_OUTPUT ?= $(CURDIR)/pi-lua_amd64.deb
.PHONY: deb
deb:
	@set -eu; test "$$(dpkg --print-architecture)" = amd64; \
	stage=$$(mktemp -d); trap 'rm -rf -- "$$stage"' EXIT; \
	$(MAKE) install PREFIX=/usr DESTDIR="$$stage"; \
	install -Dm644 packaging/control "$$stage/DEBIAN/control"; \
	install -Dm644 LICENSE "$$stage/usr/share/doc/pi-lua/copyright"; \
	install -m644 README.md "$$stage/usr/share/doc/pi-lua/"; \
	chmod 755 "$$stage"; \
	dpkg-deb --root-owner-group --build "$$stage" "$(DEB_OUTPUT)"
