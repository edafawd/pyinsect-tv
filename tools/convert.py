"""Converts one of the site's ONNX models to Core ML for the Apple TV app (needs macOS).

ONNX -> PyTorch (onnx2torch) -> Core ML ML Program. Afterwards both are run on the same inputs and
the run fails if Core ML disagrees with ONNX Runtime.

    python convert.py MODEL.onnx OUT.mlpackage --precision fp32|fp16 --inputs unit|signed|imagenet
"""

import argparse
import sys
from pathlib import Path

import coremltools as ct
import numpy as np
import onnx
import onnxruntime as ort
import torch
from onnx2torch import convert

sys.path.insert(0, str(Path(__file__).parent))
from onnx_cleanup import cleanup  # noqa: E402


def softmax(scores: np.ndarray) -> np.ndarray:
    exponentials = np.exp(scores - scores.max())
    return exponentials / exponentials.sum()


def sample(kind: str, shape: tuple, rng: np.random.Generator) -> np.ndarray:
    """Inputs like the real ones: pixels 0..1, -1..1, or ImageNet-normalised."""
    if kind == "unit":
        return rng.random(shape).astype(np.float32)
    if kind == "signed":
        return (rng.random(shape) * 2 - 1).astype(np.float32)
    return rng.normal(size=shape).astype(np.float32)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("onnx")
    parser.add_argument("out")
    parser.add_argument("--precision", choices=["fp32", "fp16"], default="fp32")
    parser.add_argument("--inputs", choices=["unit", "signed", "imagenet"], default="imagenet")
    args = parser.parse_args()

    original = onnx.load(args.onnx)
    graph_input = original.graph.input[0]
    input_name = graph_input.name
    shape = tuple(d.dim_value for d in graph_input.type.tensor_type.shape.dim)
    output_names = [o.name for o in original.graph.output]

    model = convert(cleanup(onnx.load(args.onnx))).eval()
    traced = torch.jit.trace(model, torch.zeros(shape))
    mlmodel = ct.convert(
        traced,
        inputs=[ct.TensorType(name=input_name, shape=shape, dtype=np.float32)],
        outputs=[ct.TensorType(name=name) for name in output_names],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16 if args.precision == "fp16" else ct.precision.FLOAT32,
        minimum_deployment_target=ct.target.tvOS15,
    )
    mlmodel.short_description = f"Pyinsect site model {Path(args.onnx).name}"
    mlmodel.save(args.out)

    # Check: Core ML must give the same answers as ONNX Runtime.
    session = ort.InferenceSession(args.onnx)
    reloaded = ct.models.MLModel(
        args.out, compute_units=ct.ComputeUnit.CPU_ONLY if args.precision == "fp32" else ct.ComputeUnit.ALL)
    rng = np.random.default_rng(0)
    for _ in range(5):
        x = sample(args.inputs, shape, rng)
        want = dict(zip(output_names, session.run(output_names, {input_name: x})))
        got = reloaded.predict({input_name: x})
        for name in output_names:
            a, b = want[name].reshape(-1), np.asarray(got[name], dtype=np.float32).reshape(-1)
            diff = float(np.abs(a - b).max())
            scale = float(np.abs(a).max())
            line = f"{name}: max diff {diff:.6f} (largest value {scale:.3f})"
            if name == "logits":
                same_top = int(a.argmax()) == int(b.argmax())
                probability_diff = float(np.abs(softmax(a) - softmax(b)).max()) * 100
                line += f", probability diff {probability_diff:.4f} points, same top {same_top}"
                bad = not same_top or probability_diff > 0.5 or diff > 5e-3 * max(scale, 10)
            else:
                limit = 0.02 if args.precision == "fp16" else 1e-3
                bad = diff > limit * max(scale, 1)
            print(line)
            if bad:
                sys.exit(f"Core ML model does not match the ONNX model ({name})")
    print("saved", args.out)


if __name__ == "__main__":
    main()
