# Test the Web build on a phone

Use a Mac with Godot 4.5.stable in Applications, Python 3.9 or newer and curl.
Connect the Mac and phone to the same trusted Wi-Fi network. Guest networks may
block connections between devices. Allow incoming connections to Python on
the Mac if prompted.

From the checkout root run

```sh
python3 tools/web/serve.py --host 0.0.0.0 --port 8060
```

The first build uses installed Godot templates if available. Otherwise it
downloads the 1.36 GB official archive, verifies SHA-512 and caches the two
single-thread Web templates in `.artifacts/godot-templates`. Allow a few GB of
free space. Set `GODOT` to the executable path for a different installation.
Stop with Ctrl-C. To restart without rebuilding, add `--no-build`.

The base build includes layouts and map data. It omits original art and audio.
For a full play test, the separate pack builder must populate
`.artifacts/web/packs/` and the game must have the corresponding loader.
Rebuilding the base preserves that directory. Serve only a dedicated output
directory. Anyone on the LAN can read its files while the server runs.

## First tap

Open the printed HTTP address ending in `/?phone=1` directly in Android Chrome
or iPhone Safari. Use the Mac's Wi-Fi address if a VPN selects another address.
Tap **Tap to start**. Android may enter fullscreen and lock to landscape.
On iPhone Safari rotate manually with orientation lock off. Safari on iPhone
has no landscape lock or vibration. If fullscreen is refused the page stays
playable in the browser. **Continue** dismisses the portrait prompt.

Omit the query to test automatic detection. Use `?phone=0` for desktop layout.
Physical vibration requires Android browser support and a start tap.

## Owner checklist for each device

- Record model, OS, browser, network, cold time from tap to first input,
  repeat time, peak memory if available, reloads and tab kills.
- Check the progress bar, first tap and sound. Rotate both ways and try
  Continue. Check the notch, rounded corners and home bar in landscape.
- Open Settings before play. Check previews, sound, vibration and control size.
- Choose a look and arena. Move and drop bombs together, release both fingers,
  take a hit and check the vibration toggle on Android.
- Reach results, start a second round, change outfit and try another arena.
- Reload, then background and resume. Record any missing art, lost input,
  audio interruptions or restarts with the screen and action that triggered them.

The owner confirms the visuals and device behavior.
