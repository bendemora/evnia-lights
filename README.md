# evnia-lights

Command-line control of the Ambiglow lighting on a Philips Evnia 49M2C8900 from macOS, as a stand-in for Philips Evnia Precision Center (Windows only).

## Requirements

The monitor's USB upstream port must be connected to the Mac as a data link. The lighting is run by a USB controller inside the monitor (ENE KB7730, USB ID 0CF2:B201); without that link the Mac cannot reach it. `evnia probe` tells you whether it can.

## Commands

```
evnia color <name|RRGGBB> [-b 0-100]   solid colour, optional brightness %
evnia off                              lights off (stays under Mac control)
evnia rainbow [-b 0-100]               rolling rainbow until Ctrl-C
evnia breathe <name|RRGGBB> [-b 0-100] slow pulse until Ctrl-C
evnia release                          hand lighting back to the monitor menu
evnia probe                            check the controller is reachable
```

Colour names: white, warm, red, orange, yellow, green, cyan, blue, purple, pink, magenta.

## How it works

The first time the tool takes control it saves the monitor's own 64-byte lighting state to `~/.config/evnia/baseline.bin`. `evnia release` writes that back, which returns lighting to the monitor's menu. If that file is missing, turning the monitor off and on also returns control.

## Build

```
make && make install
```

## Credit

The USB protocol was reverse-engineered by Tomas Franzen (github.com/tomasf/evnia, MIT licence). This is an independent C implementation of that documented protocol.
