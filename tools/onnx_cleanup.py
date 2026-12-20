"""Makes an ONNX graph easy for onnx2torch: float32 everywhere, constants as weights, no empty inputs."""

import numpy as np
import onnx
from onnx import TensorProto, numpy_helper


def _fp32(tensor: onnx.TensorProto) -> onnx.TensorProto:
    if tensor.data_type != TensorProto.FLOAT16:
        return tensor
    return numpy_helper.from_array(numpy_helper.to_array(tensor).astype(np.float32), tensor.name)


def cleanup(model: onnx.ModelProto) -> onnx.ModelProto:
    graph = model.graph
    for i, tensor in enumerate(graph.initializer):
        graph.initializer[i].CopyFrom(_fp32(tensor))
    for value in list(graph.input) + list(graph.output) + list(graph.value_info):
        if value.type.tensor_type.elem_type == TensorProto.FLOAT16:
            value.type.tensor_type.elem_type = TensorProto.FLOAT

    graph_outputs = {o.name for o in graph.output}
    renames: dict[str, str] = {}
    kept = []
    for node in graph.node:
        while node.input and node.input[-1] == "":
            node.input.pop()
        if node.op_type == "Constant" and node.output[0] not in graph_outputs:
            value = next(a for a in node.attribute if a.name == "value")
            tensor = _fp32(value.t)
            tensor.name = node.output[0]
            graph.initializer.append(tensor)
            continue
        if node.op_type == "Cast":
            to = next(a for a in node.attribute if a.name == "to")
            if to.i == TensorProto.FLOAT16:
                to.i = TensorProto.FLOAT
            # A cast to float of something that's already float does nothing: skip it.
            if to.i == TensorProto.FLOAT and node.output[0] not in graph_outputs:
                renames[node.output[0]] = node.input[0]
                continue
        kept.append(node)

    def resolve(name: str) -> str:
        while name in renames:
            name = renames[name]
        return name

    for node in kept:
        node.input[:] = [resolve(name) for name in node.input]
        # Clip with a max but no min: give it a min that never clips.
        if node.op_type == "Clip" and len(node.input) == 3 and node.input[1] == "":
            if not any(t.name == "__clip_no_min" for t in graph.initializer):
                graph.initializer.append(
                    numpy_helper.from_array(np.array(-1e30, dtype=np.float32), "__clip_no_min"))
            node.input[1] = "__clip_no_min"
    for output in graph.output:
        output.name = resolve(output.name)
    del graph.node[:]
    graph.node.extend(kept)
    del graph.value_info[:]
    return model
