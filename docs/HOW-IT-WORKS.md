# How it works

![Three viewpoints](images/three-views.jpg)

1. **Where are the eyes?** `EyeTracker` finds the pupils with Vision at 30 frames a second. The distance comes from the gap between them, assumed to be 63 mm. The position of the lens on the display turns that into metres from the fold. How strongly the lens magnifies is read from each frame, because the advertised field of view was 19 to 37% off on the Duo. The inner camera's sensor is turned three quarters; that was measured on a real Duo, and on other devices the app corrects itself if faces keep appearing sideways.
2. **Steady and quick.** `EyeFilter` is a One Euro filter that aims 40 ms ahead while the head moves. `ViewerEye` spreads the result over 120 frames a second and falls back to a finger, the tilt, or a slow sway.
3. **Two screens, one space.** `Stage` places each half of the display in space using the hinge angle. `OffAxis` gives each half its own skewed frustum whose edges pass through the corners of the glass. At the fold both halves agree, which the tests check.
4. **In front of the glass.** `SolidPlace.fit` finds the largest size at which the whole figure still lands on glass from the middle and from both sides. A figure cut off by the edge would be pulled back behind it.
5. **Reasons to believe it.** A shadow and a reflection tie the figure to the table, highlights slide over it as you move, and a grid room behind the glass gives the eye a scale. A line of light marks where the glass is, and the figure covers it: what hides something must stand in front of it.
6. **The open eye.** When the viewer closes one eye for a while, the picture is drawn for the other one. The eyes are 6 cm apart, so the point between them would be wrong by about 9 degrees at 20 cm.
7. **Photos.** `HologramMaker` measures depth with Depth Anything V2 Small, cleans the edges, cuts out the subject and fills in what was behind it. The photo is extruded along the lines of sight, so from the resting position it is exactly the original.
8. **Glasses.** Two views 63 mm apart are drawn in one pass, the left into red and the right into green and blue, each in its own half of the depth range.

## The map

| Folder | Contents |
|---|---|
| `HoloFold/Engine` | Eyes, geometry, renderer and shaders. The shaders are compiled at launch, so no extra Xcode download is needed |
| `HoloFold/Library` | Photos to holograms, storage, wallpapers |
| `HoloFold/Views` | Screens |
| `HoloFold/Solids` | Figures: `.solid` geometry and textures |
| `tools/pack_solid.py` | Converts GLB to `.solid` |
| `store` | App Store texts and screenshots |
