# BeamNG.drive

The BeamNG mod (`g27bridge.zip`, source in `mod/`) sends the steering force of the car you're driving to the bridge on your own PC (UDP, `127.0.0.1:4445`).

Without Logitech's driver, BeamNG can't use the G27 for force feedback, so its own FFB never runs. The mod registers a virtual FFB device instead (`hydros.enableVirtualWheel`), which runs BeamNG's complete FFB pipeline and hands the finished force to the mod at 200 Hz. That includes everything BeamNG does to keep the steering stable:

- it predicts the wheel position between frames
- smoothing (BeamNG's default setting, 150)
- damping fitted to each car's measured steering stiffness
- a soft limit near full force instead of a hard clip
- the low-speed reduction
- the soft lock at the end of the car's steering range

Some cars have a very stiff steering force: the scintilla's is 13× the default, so about 1° of rack lag asks for full torque. Without these steps, cars like that shake the wheel hard at speed.

If a game version lacks that hook, the mod falls back to the raw signal the pipeline starts from: how far the steering rack lags the position your steering input asks for, sampled on every physics step and averaged per send. The status line shows which mode is running (`bng` or `raw`).

Do the general setup in the [main README](../../../README.md) first (driver removal, Python install).

## 1. Install the mod

Copy `g27bridge/apps/beamng/g27bridge.zip` (don't unzip it) into your BeamNG user folder's `mods` folder. The launcher's *Manage User Folder → Open in Explorer* takes you there. Make sure the mod is enabled in-game under *Mods → Mods Manager*.

If you edit the Lua in `mod/`, re-zip it so that `lua/` is at the top of the zip.

**Updating:** replace the zip in your `mods` folder when you update this repo, then reload the vehicle (`Ctrl+R`). Older copies of the mod (`G27B2` packet) still work but send the raw force. Copies from before `G27B2` read the wrong beam and give no real force: the bridge ignores them, holds a plain centering spring, and says `OLD MOD` in the status line.

## 2. Bind the controls

Run the bridge first (step 3) so the wheel is in native mode before you bind anything. Native mode gives separate pedal axes, the clutch and the shifter. Then, in *Options → Controls → Bindings*:

- **Steering**: the wheel axis. Set *Steering wheel rotation* to the same range the bridge uses (default 540°). **Turn force feedback off** on this binding; the bridge supplies it.
- **Throttle / Brake / Clutch**: each pedal's own axis. If a pedal reads full when released, tick *Inverted*.
- **H-shifter**: under the gearbox bindings, bind each gear (1–6, R) to its shifter position. Push the shifter down to select reverse. Choose a manual gearbox in the vehicle, or set the transmission mode to one that accepts a H-shifter.

## 3. Drive

```
python -m g27bridge beamng          (or double-click start_beamng.bat)
```

The status line shows the mode (`bng` = BeamNG's FFB pipeline, `raw` = fallback), `ffb` (the game's steering force, where 100% is BeamNG's full torque at its default FFB strength of 100) and its `peak`. Tune the weight with `+`/`-` (`strength`). Below 5 km/h the force is scaled down to 10% at standstill, as BeamNG does by default, so tyre scrub doesn't fight you when parking.

In `bng` mode BeamNG already damps the wheel, so the bridge's own `damping` adds to it. If the wheel feels heavy or slow to return, lower it with `[`.

After you reset or reload a car, or pause for a moment, BeamNG raises the force limit back to full over up to 10 seconds so it doesn't kick. That's normal.

## BeamNG settings (`config/beamng.json`)

These come on top of the [common settings](../../../README.md#settings-configgamejson-created-when-you-press-s).

| Setting | Default | Meaning |
|---|---|---|
| `port` | 4445 | UDP port the mod sends to (the mod's port is fixed in its Lua) |

A `config.json` saved by older versions in the repo root is still read until you save a new `config/beamng.json`. The old `full_scale` setting is no longer used and is dropped the next time you save.

## Troubleshooting

- **Status stays on `waiting for game...`**: the mod isn't loaded or isn't sending. Check it's enabled, then press `Ctrl+R` to reload the vehicle. Open the console (`~`) and look for lines tagged `g27bridge`.
- **Status shows `NO RACK (spring only)`**: this vehicle steers in a way the mod can't read. You'll get a plain centering spring for that car. The console message says how many steering hydros it found.
