PREFIX ?= /opt/homebrew

evnia: evnia.c
	clang -O2 -Wall -Wextra -o evnia evnia.c -framework IOKit -framework CoreFoundation

install: evnia
	install -m 755 evnia $(PREFIX)/bin/evnia

clean:
	rm -f evnia

.PHONY: install clean
