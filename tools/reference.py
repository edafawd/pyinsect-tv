"""Identifies photos with the original ONNX model, the way the Pyinsect site and executor do.

Prints one JSON line per photo: top 3 classes with confidence (%) and the similarity score.
Used to check that the Apple TV app (Core ML) gives the same answers.

    python reference.py MODEL.onnx LOWRES.onnx PHOTO...
"""

import json
import sys

import numpy as np
import onnxruntime as ort
from PIL import Image, ImageOps

MEAN = np.array([0.485, 0.456, 0.406], dtype=np.float32)
STD = np.array([0.229, 0.224, 0.225], dtype=np.float32)
LOW_RES_SIDE = 200


def preprocess(image: Image.Image) -> np.ndarray:
    """Shorter side to 256 (Pillow bilinear), centre 224x224, ImageNet normalisation, CHW."""
    width, height = image.size
    if width < height:
        size = (256, int(256 * height / width))
    else:
        size = (int(256 * width / height), 256)
    image = image.resize(size, Image.BILINEAR)
    left = int(round((size[0] - 224) / 2.0))
    top = int(round((size[1] - 224) / 2.0))
    image = image.crop((left, top, left + 224, top + 224))
    pixels = (np.asarray(image, dtype=np.float32) / 255.0 - MEAN) / STD
    return pixels.transpose(2, 0, 1)[None].astype(np.float32)


def main() -> None:
    model, low_res = (ort.InferenceSession(p) for p in sys.argv[1:3])
    for path in sys.argv[3:]:
        image = ImageOps.exif_transpose(Image.open(path)).convert("RGB")
        session = low_res if min(image.size) < LOW_RES_SIDE else model
        logits, sim = session.run(["logits", "sim"], {"input": preprocess(image)})
        scores = np.exp(logits[0] - logits[0].max())
        probabilities = scores / scores.sum() * 100
        top = np.argsort(-probabilities)[:3]
        print(json.dumps({
            "photo": path.split("/")[-1],
            "lowRes": session is low_res,
            "top3": [[int(i), float(probabilities[i])] for i in top],
            "sim": float(sim[0]),
        }))


if __name__ == "__main__":
    main()
