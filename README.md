![HoloFold](docs/images/banner.jpg)

# HoloFold

**Fold an iPhone Duo to a right angle, stand it on a table, and a figure stands up in front of the glass.**
The front camera finds your eyes and the picture is redrawn for exactly where they are, up to 120 times a second.

[עברית](README.he.md) · [Guide](docs/GUIDE.md) · [How it works](docs/HOW-IT-WORKS.md) · [Support](SUPPORT.md) · [Privacy](PRIVACY.md) · [Licence](LICENSING.md)

<p align="center"><img src="docs/images/lean.gif" width="480" alt="The folded display seen while leaning left and right: the dragon keeps its place and shows its sides"></p>

## What it does

- **Six full 3D figures** with sides and a back. They stand on the lower half, in front of the upper one. Drag to turn them around.
- **Any photo becomes a hologram**, measured on the phone in a few seconds.
- **Three styles:** real, hologram and particles.
- **Red and cyan glasses mode:** a separate view for each eye, so true stereo depth.
- **Wallpapers:** a Live Photo that sways, or a still for Apple's Spatial Scene.
- **Every pose:** tabletop, book, open and closed. Other iPhones and iPads get a flat window.
- **Private:** no account, no server, nothing leaves the device. English and Hebrew.

![The six figures](docs/images/figures.jpg)

### Lean over and see around the corner

![New York corner seen from the left, the middle and the right](docs/images/three-views.jpg)

### Real, hologram, and red and cyan glasses

![The dragon in three styles](docs/images/styles.jpg)

<p align="center"><img src="docs/images/app-en-home.jpg" width="300" alt="Home screen"> <img src="docs/images/app-en-keeper.jpg" width="300" alt="Viewer with controls"></p>

The pictures of the folded display are renders by the app's own engine from the viewer's eye. They are not photographs of a phone.

## Build it

You need a Mac with Xcode 27.1 or later and, for the full effect, an iPhone Duo. The app runs on iOS 18 and later.

```bash
git clone https://github.com/hoodini/holofold.git
```

```bash
open holofold/HoloFold.xcodeproj
```

Choose your team under Signing & Capabilities, pick your phone and press Run. [The guide](docs/GUIDE.md) covers setup, use, adding your own figure and fixing problems.

## What to expect

- The effect is for **one viewer**: the picture is right only from where your eyes are.
- Both eyes see the same image, as on any normal display, so closing one eye makes it stronger. The glasses mode solves this.
- A photo only knows what the camera saw, so it has relief but no back. Full figures do not have this limit.
- iOS does not give wallpapers the camera, so a wallpaper cannot follow your eyes.

## Built on

- Robert Kooima, [Generalized Perspective Projection](https://www.aminer.org/pub/5f0e1f689fced0a24ba21938/generalized-perspective-projection): the off-axis projection for each half of the display. The author's own page is no longer online
- Casiez, Roussel and Vogel, [1€ Filter](https://gery.casiez.net/1euro/) (2012): steady eyes without lag
- Yang et al., [Depth Anything V2](https://github.com/DepthAnything/Depth-Anything-V2) (2024), in [Apple's Core ML version](https://huggingface.co/apple/coreml-depth-anything-v2-small): depth from one photo
- [Designing for iPhone Duo](https://developer.apple.com/design/human-interface-guidelines/): hinge, fold and display areas

The figures are original designs, made for this app with AI image and 3D tools.

## Licence

The code is source-available under [PolyForm Shield 1.0.0](LICENSE.md): use it, learn from it, change it, but do not build a competing product. Name, icon and figures are not included. [Details](LICENSING.md).

Made by [Yuval Avidani](https://yuv.ai) · LET'S FLY HIGH
