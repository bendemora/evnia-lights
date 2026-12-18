# Evnia Lights

<img src="docs/icon.png" alt="Evnia Lights icon" width="128" align="right">

Evnia Lights lets you control the Ambiglow lighting on the back of a **Philips Evnia 49M2C8900** monitor from a Mac.

Philips only makes its Evnia Precision Center software for Windows, so on a Mac the lighting is normally limited to the monitor's own on-screen menu. Evnia Lights adds a rainbow icon to your menu bar. Click it to pick a colour, set the brightness, run an effect or turn the lights off.

It is free, open source and unofficial. It is not made, supported or endorsed by Philips.

## What it can do

- Set the lighting to any colour, from 11 one-click presets or a colour picker
- Change the brightness
- Run a rolling **Rainbow** effect, or **Breathe** (a slow pulse in your chosen colour)
- Turn the lights off
- Hand the lighting back to the monitor's own settings whenever you like
- Remember your choice and put it back after a restart, or when your Mac or monitor wakes up
- Open automatically when you log in, if you switch that on
- Appear in **Home Assistant** as a colour light, so you can control it from dashboards, automations and voice assistants, and from Apple Home, Google Home or Alexa through Home Assistant
- A command-line tool, `evnia`, for scripts, Shortcuts and automation

## What you need

- A Philips Evnia **49M2C8900** or **49M2C8900L**. Other Evnia models are untested; see [Other monitors](#other-monitors).
- A Mac running macOS 13 Ventura or later. Apple Silicon and Intel Macs are both supported.
- **A USB data connection from the monitor to the Mac.** This is the part people most often miss. The lighting is run by a small USB chip inside the monitor, so the Mac can only reach it over USB. A video cable on its own (HDMI or DisplayPort) is not enough. See [Connecting the monitor](#connecting-the-monitor).

## Install

1. Download the latest `Evnia-Lights-<version>.dmg` from the [Releases page](https://github.com/bendemora/evnia-lights/releases).
2. Open the DMG and drag **Evnia Lights** onto the **Applications** folder.
3. Open **Evnia Lights** from your Applications folder.

### The first time you open it

Evnia Lights is a free community project, so it isn't signed with a paid Apple Developer ID. The first time you open it, macOS will say it can't verify the app. This is expected. To allow it, once:

1. Click **Done** on the warning.
2. Open **System Settings**, then **Privacy & Security**.
3. Scroll down to **Security**. You'll see a line about Evnia Lights being blocked. Click **Open Anyway**.
4. Enter your Mac password and click **Open**.

macOS only shows that button for about an hour after you tried to open the app, so if you don't see it, try opening the app again first. After this, Evnia Lights opens normally.

If you prefer Terminal, this does the same thing:

```
xattr -dr com.apple.quarantine "/Applications/Evnia Lights.app"
```

All the source code is in this repository if you'd like to check it or [build it yourself](#build-from-source).

## Connecting the monitor

The Mac needs to see the monitor's built-in USB hub. Either of these works:

- **USB-B cable.** Connect the square USB-B upstream port on the back of the monitor to your Mac with a USB-B to USB-C (or USB-A) cable. This is the most dependable option.
- **Single USB-C cable.** If your Mac uses the monitor's USB-C port for video, the USB link can travel over the same cable. If the lights still aren't found, check the monitor's on-screen menu for a USB setting and try the option that favours data speed, or use a USB-B cable instead.

To check, click the rainbow icon. A green dot and **Monitor lighting connected** means you're ready. A red dot means the Mac can't see the lighting chip yet.

You can also check in Terminal: `ioreg -p IOUSB | grep -i 0cf2` should print a line once the monitor's USB link is working.

## Using it

Click the rainbow icon in the menu bar.

| Control | What it does |
|---|---|
| Colour swatches | Set the lights to that colour straight away |
| Custom colour, then **Apply** | Choose any colour from the picker |
| Brightness slider | Dims or brightens the current colour or effect when you let go |
| **Rainbow** | Colours roll around the lights continuously |
| **Breathe** | A slow pulse in the colour you last chose |
| **Lights off** | Turns the lighting off |
| **Monitor's own settings** | Gives the lighting back to the monitor's on-screen menu |
| **Open at login** | Starts Evnia Lights automatically when you log in |
| Refresh arrow | Checks the connection again, for example after plugging in the cable |

Effects keep running while Evnia Lights is open. Quitting the app stops them.

## Home Assistant

Evnia Lights can add the monitor lighting to Home Assistant as a colour light, with brightness and the Rainbow, Breathe and Monitor settings effects. You can then use it in dashboards, scenes and automations like any other light. For example, you can turn it blue when a meeting starts, or off when you leave the room.

It connects over MQTT, using Home Assistant's automatic discovery, so there is nothing to configure in YAML.

### Before you start

You need an MQTT broker that Home Assistant uses. Most people use the **Mosquitto broker** add-on:

1. In Home Assistant, go to **Settings**, **Add-ons**, **Add-on store**, and install **Mosquitto broker**. Start it.
2. Go to **Settings**, **Devices & services**. Home Assistant will offer to set up **MQTT**. Accept it.
3. Create a login for Evnia Lights to use. The simplest way is a new Home Assistant user, for example `evnia`, under **Settings**, **People**, **Users** (you may need to turn on **Advanced mode** in your profile to see Users). The Mosquitto add-on accepts Home Assistant user logins.

### Connect Evnia Lights

1. Click the rainbow icon and switch on **Share with Home Assistant**.
2. Under **MQTT broker settings**, enter:
   - **Broker address**: your Home Assistant's address, such as `homeassistant.local` or its IP address
   - **Port**: `1883` (or `8883` with **Use TLS** if your broker is set up for it)
   - **Username** and **Password**: the login from step 3 above
3. Click **Save and connect**. The dot turns green when it's connected.

A new device called **Evnia Ambiglow** then appears in Home Assistant under the MQTT integration, with a light entity, usually `light.evnia_ambiglow`.

The password is stored in your Mac's keychain. After you update Evnia Lights, macOS may ask whether it can use that saved password. Choose **Always Allow**.

### What Home Assistant sees

| In Home Assistant | On the monitor |
|---|---|
| Turn on, with a colour | That solid colour |
| Brightness | Dims or brightens the current colour or effect |
| Effect: Rainbow | Rolling rainbow |
| Effect: Breathe | Slow pulse in the current colour |
| Effect: Monitor settings | Hands the lighting back to the monitor's own menu |
| Turn off | Lights off |

Changes made in the menu bar app show up in Home Assistant too.

The light shows as **unavailable** in Home Assistant whenever it can't be controlled: when the Mac is asleep or off, Evnia Lights isn't running, or the monitor's USB link isn't connected. Switching on **Open at login** keeps it available whenever your Mac is on.

### Apple Home, Google Home and Alexa

Once the light is in Home Assistant, Home Assistant can share it with other systems. For Apple Home, add Home Assistant's **HomeKit Bridge** integration and include `light.evnia_ambiglow`. It then appears in the Home app and Siri as a colour light. Google Home and Alexa work the same way through Home Assistant Cloud or their own Home Assistant integrations.

### Turning it off

Switching off **Share with Home Assistant** removes the device from Home Assistant.

## Command-line tool

The app contains a command-line tool called `evnia`. To use it from Terminal, link it onto your path:

```
sudo ln -sf "/Applications/Evnia Lights.app/Contents/MacOS/evnia" /usr/local/bin/evnia
```

Then:

```
evnia color blue                 # a named colour
evnia color FF8800 -b 40         # any hex colour, at 40% brightness
evnia rainbow                    # rolling rainbow until Ctrl-C
evnia breathe purple -b 60       # slow purple pulse until Ctrl-C
evnia off                        # lights off
evnia release                    # back to the monitor's own settings
evnia probe                      # check the connection and show the controller's state
evnia --version
```

Colour names: white, warm, red, orange, yellow, green, cyan, blue, purple, pink, magenta.

The tool returns exit code 0 on success and 1 on failure, so it works well in scripts and in Shortcuts with the **Run Shell Script** action. If you use the command line while the app is running an effect, stop the effect in the app first.

## Troubleshooting

**The dot stays red.** The Mac can't see the lighting chip. Check the USB connection described in [Connecting the monitor](#connecting-the-monitor), then press the refresh arrow. Plugging the cable into a different port on the Mac sometimes helps.

**The lights don't change, but the dot is green.** Run `evnia probe` in Terminal and [open an issue](https://github.com/bendemora/evnia-lights/issues) with what it prints and your monitor's exact model number.

**I want the monitor's own lighting back.** Click **Monitor's own settings**. If that ever fails, turn the monitor off and on with its power button.

**"Open at login" won't turn on.** Make sure Evnia Lights is in your Applications folder, then try again.

**Home Assistant says "Wrong username or password" or "Not authorised".** Check the login under **MQTT broker settings**. If you use the Mosquitto add-on, a Home Assistant user's username and password work. Restart the add-on after creating a new user if it still refuses.

**Home Assistant says it can't reach the broker.** Check the broker address and port. Try the IP address of your Home Assistant instead of `homeassistant.local`.

**An effect stopped on its own.** This happens if the monitor sleeps or the cable is unplugged. Press the refresh arrow and the app will pick up where it left off.

## Other monitors

The lighting chip and its commands were worked out on the 49M2C8900. Other Evnia monitors with Ambiglow may use the same chip (an ENE controller with USB ID `0CF2:B201`), in which case Evnia Lights could work on them too, but this hasn't been tested. If you try it on another model, please [open an issue](https://github.com/bendemora/evnia-lights/issues) and say whether it worked, with the output of `evnia probe`.

## How it works

The monitor's lighting is run by an ENE KB7730 controller that appears to the Mac as a USB device (`0CF2:B201`). Evnia Lights sends it vendor-specific USB control requests:

- a short command that puts the lights under software control
- 132 bytes of colour data, one red, green and blue value for each of the 44 LEDs
- a command that restores the monitor's own settings

The first time Evnia Lights takes over the lights, it saves a copy of the monitor's own lighting state to `~/.config/evnia/baseline.bin`. **Monitor's own settings** writes that copy back.

For Home Assistant, the app keeps one connection open to your MQTT broker, announces the light using Home Assistant's MQTT discovery, and listens for commands on its own topic. Each Mac running Evnia Lights appears as its own device.

No drivers, background services or system changes are installed. Your preferences are stored in the app's standard macOS preferences file.

## Build from source

You need the Xcode Command Line Tools (`xcode-select --install`).

```
git clone https://github.com/bendemora/evnia-lights.git
cd evnia-lights
make release        # builds build/Evnia Lights.app and the DMG
make && sudo make install   # or just the command-line tool, into /usr/local/bin
```

The code is small and kept in a handful of files:

- `evnia.c` is the command-line tool that talks to the monitor
- `app/EvniaLights.swift` is the menu bar app
- `app/HomeAssistant.swift` and `app/MQTT.swift` add the Home Assistant connection
- `tools/make-icon.swift` draws the icon
- `scripts/build-release.sh` builds the universal app and DMG

## Credits

The USB protocol for the 49M2C8900's lighting was reverse-engineered and documented by [@tomasf](https://github.com/tomasf/evnia) (MIT licence). Evnia Lights is an independent implementation of that published work.

## Licence

MIT. See [LICENSE](LICENSE).

Philips and Evnia are trademarks of their respective owners. This project is not affiliated with, endorsed by or supported by Philips. Use it at your own risk.
