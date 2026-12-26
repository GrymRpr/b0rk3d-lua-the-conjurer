# The Conjurer

a stage-magic act for free roam. pull a formation of floating props out of a puff of smoke, spin them around you, then finish with a trick.

a Lua script for the **b0rk3d** RDR2 Online mod menu.

![The Conjurer menu in b0rk3d](images/the_conjurer_menu.png)

## what it does

- **props** - pick a set: Mixed, Skulls, Lanterns, Pumpkins, Horseshoes, Knives, Campfire kit, Parlour, Signs, Fence posts, or type in your own model name with Custom model.
- **formation** - Flat ring, Vertical wheel, Double ring, Helix, Crown or Figure eight. size, height, spin and bob are sliders and change live.
- **entrance effect** - purple, orange or green magician smoke, a firework burst, or nothing.
- **prop trail** - small flames, smoulder or fireflies riding on every prop while it floats.
- **follow me** - the formation tracks you as you walk.
- **tricks** - finish the act: Scatter, Fountain, Rain down, Implode, or Gather to pull scattered props back into the formation. trick power sets how hard they go.

## networking

the props are networked objects and the smoke, bursts and trails use the networked particle natives, so everyone in the session sees the show.

the coloured glow lights are the one exception. they're an immediate-mode draw with no network version - only you see those.

## install

1. drop `the_conjurer.lua` into b0rk3d's `scripts` folder.
2. load it from the LUA Loader tab. it shows up as **The Conjurer**.

works with b0rk3d 2.8 and V3.

## saved settings

on b0rk3d builds with the storage library your settings are kept in `scripts/config/the_conjurer_saves.json`. they load before the menu is built, so every control opens where you left it. only settings are saved, never whether the act is running.

the custom model box can't be pre-filled, so the script tells you which name came back when it loads. **Reset settings to defaults** in the Lab puts everything back.

on an older build without storage the script just uses its defaults every time.

## housekeeping

hit **Vanish / clean up** before you unload or reload the script, or the spawned props get left behind.

## credit

MIT licensed. if you use or build on this, please credit **GrymRpr / b0rk3d**.

- b0rk3d: https://github.com/GrymRpr/b0rk3d-V2
- YouTube: https://www.youtube.com/@Grym-b0rk3d
