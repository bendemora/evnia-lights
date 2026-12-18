PREFIX ?= /usr/local
VERSION := $(shell tr -d '[:space:]' < VERSION)

# The command-line tool on its own, for this Mac's architecture.
evnia: evnia.c
	clang -O2 -Wall -Wextra -DEVNIA_VERSION='"$(VERSION)"' -o evnia evnia.c -framework IOKit -framework CoreFoundation

install: evnia
	install -d $(PREFIX)/bin
	install -m 755 evnia $(PREFIX)/bin/evnia

# The universal app and DMG.
release:
	scripts/build-release.sh $(VERSION)

clean:
	rm -rf evnia build

.PHONY: install release clean
