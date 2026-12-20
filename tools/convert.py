"""Converts the Pyinsect ONNX models to Core ML for the Apple TV app (needs macOS).

ONNX -> PyTorch (onnx2torch) -> Core ML ML Program, kept in float32 so answers match the site.
Afterwards both models are run on random inputs and the run fails if Core ML disagrees with ONNX.

    python convert.py MODEL.onnx OUT.mlpackage
"""

import sys

import coremltools as ct
import numpy as np
import onnx
import onnxruntime as ort
import torch
from onnx2torch import convert


def main() -> None:
    onnx_path, out_path = sys.argv[1:3]
    graph = onnx.load(onnx_path)
    # onnx2torch can't handle optional inputs left empty (Clip with only a min, in the sim head).
    for node in graph.graph.node:
        while node.input and node.input[-1] == "":
            node.input.pop()
    model = convert(graph).eval()
    example = torch.zeros(1, 3, 224, 224)
    traced = torch.jit.trace(model, example)

    mlmodel = ct.convert(
        traced,
        inputs=[ct.TensorType(name="input", shape=(1, 3, 224, 224), dtype=np.float32)],
        outputs=[ct.TensorType(name="logits"), ct.TensorType(name="sim")],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT32,
        minimum_deployment_target=ct.target.tvOS15,
    )
    mlmodel.short_description = "Pyinsect 2.8 Oregon (damagefix2): insect classifier"
    mlmodel.save(out_path)

    # Check: Core ML (CPU, float32) must give the same scores as ONNX Runtime.
    session = ort.InferenceSession(onnx_path)
    reloaded = ct.models.MLModel(out_path, compute_units=ct.ComputeUnit.CPU_ONLY)
    rng = np.random.default_rng(0)
    for _ in range(5):
        x = rng.normal(size=(1, 3, 224, 224)).astype(np.float32)
        logits, sim = session.run(["logits", "sim"], {"input": x})
        got = reloaded.predict({"input": x})
        logit_diff = float(np.abs(got["logits"].reshape(-1) - logits.reshape(-1)).max())
        sim_diff = float(np.abs(got["sim"].reshape(-1) - sim.reshape(-1)).max())
        print(f"max logit diff {logit_diff:.5f}, sim diff {sim_diff:.6f}")
        if logit_diff > 0.01 or sim_diff > 0.001:
            sys.exit("Core ML model does not match the ONNX model")
    print("saved", out_path)


if __name__ == "__main__":
    main()
