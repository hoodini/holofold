# HoloFold guide

## Install on your phone

1. Open `HoloFold.xcodeproj` in Xcode 27.1 or later.
2. Select the HoloFold target, then Signing & Capabilities, and choose your team. If Xcode says the bundle identifier is taken, change it.
3. Connect the phone, unlock it, allow the Mac, and turn on Developer Mode if iOS asks (Settings, Privacy & Security).
4. Press Run.

## See the first hologram

1. Open a figure.
2. Fold the Duo to about 105 degrees and stand it on a table like a laptop.
3. The camera is in one half only. If the app says the camera is on the table, turn the phone around.
4. Sit 35-45 cm away, with your face in some light. The dot at the top turns cyan when your eyes are found.
5. Move your head slowly sideways. Close one eye and wait a second: the picture moves over to the open one, and the effect gets much stronger.

| Control | What it does |
|---|---|
| Drag | Turns a figure; with a photo, looks around it |
| Tap | Shows or hides the controls. They also leave after 6 seconds |
| Slider | How far it comes toward you |
| Glasses | Red and cyan stereo. Red lens on the left eye |
| Subject only | Photos: cuts out the main subject |

## Make one from a photo

Choose a photo with one clear subject and some distance behind it. People, animals, statues and objects work best. Flat scenes such as documents do not.

## Set a wallpaper

1. Tap Wallpaper and choose Living (Live Photo) or Tilt (still).
2. Open Settings, Wallpaper, Add New Wallpaper, Photos, and pick it.
3. Turn on the Live button, or Spatial Scene.

## Add your own figure

1. Get a GLB with one material and colour, roughness and normal textures. Around 60,000 triangles is a good size. Make sure you own the rights.
2. Convert it (needs Python with `numpy` and `Pillow`):

   ```bash
   python3 tools/pack_solid.py figure.glb HoloFold/Solids figure
   ```
3. Add a picture for its card: `HoloFold/Solids/figure-card.jpg`, 800 x 1000.
4. Add a line to `Solid.all` in `HoloFold/Engine/Solid.swift`. `turn` is the starting angle and `lift` makes it hover.
5. Run `xcodegen generate` and build.

## When something is wrong

| Problem | Try |
|---|---|
| "Looking for your eyes" stays on | More light on the face, 35-45 cm away, camera half standing up, fold at about 105 degrees |
| It looks flat | Close one eye, dim the room, hide the controls, or use red and cyan glasses |
| The figure looks stretched | It is right only from your own position. People beside you, and cameras, see it distorted |
| Camera is off | Settings, Apps, HoloFold, Camera |
