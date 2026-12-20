# Pyinsect for Apple TV

Identifies insects in your **iCloud Photos** on an Apple TV, using the Pyinsect 2.8 Oregon
model (`damagefix2`, 281 classes) through Core ML. Built for the Apple TV HD (A1625, tvOS 15 or later).

1. Turn on iCloud Photos on the Apple TV: **Settings › Users and Accounts › iCloud › iCloud Photos**.
2. Take insect photos on your phone with iCloud Photos on.
3. Open Pyinsect on the TV, pick a photo, and it shows the best three guesses.
   Invasive species are shown in red. "Insect not in my list" and "Unable to determine" work like the site.

## Getting the .ipa

GitHub builds it on a Mac for every push to `main`: open **Actions › Build Apple TV app ›** the
newest run › **Artifacts › PyinsectTV-ipa** (it downloads as a .zip with the .ipa inside).
Pushing a tag like `v1.0` also attaches the .ipa to a release.

The .ipa is **unsigned**: sign and install it with your sideloading tool.

## How the build works

- `tools/convert.py`: ONNX → PyTorch → Core ML (float32), then checks Core ML gives the same scores as ONNX.
- `tools/verify` + `tools/reference.py` + `tools/compare.py`: runs the app's own Swift code on
  `testphotos/` and fails the build if its answers differ from the Python/ONNX pipeline.
- `App/Shared/Preprocess.swift` copies the site's Pillow-style resize (shorter side 256, centre 224).
  Don't replace it with Core Image / UIKit scaling: borderline photos would get different answers.
- To change the model, change `MODEL_COMMIT` / `MODEL_NAME` in `.github/workflows/build.yml`,
  `tools/classes.json`, and the `minSimilarity` values in `App/Shared/Identifier.swift`.
