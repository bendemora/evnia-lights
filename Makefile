PREFIX ?= /opt/homebrew

evnia: evnia.c
	clang -O2 -Wall -Wextra -o evnia evnia.c -framework IOKit -framework CoreFoundation

install: evnia
	install -m 755 evnia $(PREFIX)/bin/evnia

clean:
	rm -f evnia

.PHONY: install clean

APP = Evnia Lights.app

app: app/EvniaLights.swift app/Info.plist
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS"
	cp app/Info.plist "$(APP)/Contents/Info.plist"
	swiftc -O -parse-as-library -o "$(APP)/Contents/MacOS/EvniaLights" app/EvniaLights.swift
	codesign --force --sign - "$(APP)"

install-app: app
	mkdir -p "$(HOME)/Applications"
	rm -rf "$(HOME)/Applications/$(APP)"
	cp -R "$(APP)" "$(HOME)/Applications/"

.PHONY: app install-app
