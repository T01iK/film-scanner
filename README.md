# Film Scanner

![The app with a black & white negative in the scanner](screenshot.png)

A Mac app for the **SilverCrest SND 3600 B1**, a USB scanner for 35 mm negatives and slides (USB ID `0c45:6353`, Sonix chip).

The program on the scanner's CD needs QTKit and 32-bit code, so it doesn't run on current macOS. The scanner doesn't show up in
Image Capture either, because it is a USB video device rather than a scanner. This app talks to it directly over USB. No driver is needed.

## Features

- Live view, turned into a positive
- Colour negatives, black & white negatives and slides
- 2368 × 1576 scans, the sensor's full resolution, in about 4 seconds
- Up to three exposures joined into one picture, so dense parts of the film keep their detail
- One-time light calibration that evens out the lamp
- Rotate, mirror, brightness; saves JPEG or 16-bit TIFF
- Row of finished scans: click for Quick Look, Cmd-click to select several, right-click to open or delete

## Install

For Macs with Apple silicon, macOS 14 or newer (tested on macOS 27 only).

1. Download the zip from [Releases](https://github.com/T01iK/film-scanner/releases), unpack it and move **Film Scanner** to Applications.
2. Open it. macOS will refuse, because the app is not notarized by Apple.
3. Go to System Settings → Privacy & Security, scroll down and click **Open Anyway**. This is needed only once.

If you would rather not do that, or have an Intel Mac, build it yourself.

## Build

Needs Xcode or its command line tools, and [Homebrew](https://brew.sh).

```sh
brew install libusb
./build.sh
open "Film Scanner.app"
```

The linker warns that libusb "was built for newer macOS version". That is expected.

## Use

1. Plug in the scanner, open the app and choose the film type.
2. Once, with no film inside, press **Calibrate light**.
3. Slide the film until the frame fills the live view.
4. Press **Mirror** if writing reads backwards and **Rotate** if needed, then **Scan** (or Return). Don't move the film until the app says you can.

Scans are saved to `~/Pictures/Film Scans` unless you pick another folder.

For testing there is also a command line mode (close the app first, only one program can use the scanner):

```sh
"Film Scanner.app/Contents/MacOS/Film Scanner" --scan out.jpg --film color|bw|slide [--quarter 0-3] [--mirror] [--brightness -1...1]
```

## What has been tested

Tested on one Mac, with one scanner and one black & white film. Colour negatives and slides should work but their colours have not been
checked on real film. The button on the scanner and unplugging during a scan are not tested either.

## Source

| File | What it does |
| --- | --- |
| `Sources/usb.c` | Finds the scanner, switches modes, sets the exposure, collects pictures |
| `Sources/picture.c` | Joins exposures, evens out the light, makes the live view and the finished picture |
| `Sources/scanner.h` | Interface of the two C files, used by Swift |
| `Sources/Scanner.swift` | Automatic exposure and the steps of a scan |
| `Sources/Pictures.swift` | Film types, rotation, calibration file, saving |
| `Sources/Model.swift` | State of the app and everything the buttons do |
| `Sources/Views.swift` | The window |
| `Sources/Main.swift` | App start and command line mode |
| `Resources/icon.swift` | Draws the app icon: `swift Resources/icon.swift`, then rebuild |

## How the scanner works

Found by watching the device and reading the original software.

- It has two picture modes, both over UVC (USB video):
  - **Frame 1:** 592 × 392 YUY2, processed by the chip, about 23 pictures a second. Used for the live view.
  - **Frame 2:** announced as YUY2 1184 × 1576, but really the raw sensor: 2368 × 1576, 8-bit Bayer (BGGR), 5 pictures a second. Used for scans.
- Switching to frame 2 takes about 2 s, going back 1.3 s. The switch only works if the video interface goes through alternate setting 0.
- Exposure is the standard UVC control, in steps of 0.1 ms, coarse below about 10 steps. A change shows in the second picture after the request.
- The sensor is linear, with a black level of about 4.5 out of 255.
- In frame 2 the chip's automatic white balance runs away: red and blue rise 1–2 % with every picture, and no USB control turns it off.
  So each colour is matched separately when exposures are joined.
- The UVC still-picture trigger works but is no faster.
- 2368 × 1576 is all there is. The original software gets its larger sizes by enlarging.

## Licence

[MIT](LICENSE). The app includes [libusb](https://libusb.info) 1.0.30, unmodified, under the
[LGPL 2.1](Resources/libusb-LICENSE.txt). To use another version of libusb, install it and run `build.sh`.

This project has nothing to do with SilverCrest or Sonix.
