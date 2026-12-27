"""Makes ios/Empanadas/Resources/PhotoCheck.mlpackage from Content/Safety's model (pip install coremltools)."""
import json
import shutil
from pathlib import Path

import coremltools as ct
import numpy as np
from coremltools.converters.mil import Builder as mb

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "ios/Empanadas/Resources/PhotoCheck.mlpackage"

model = json.loads((ROOT / "Content/Safety/model.json").read_text())
blob = (ROOT / "Content/Safety/model.bin").read_bytes()
layers = model["modelTopology"]
layers = layers.get("model_config", layers)["config"]
layers = layers["layers"] if isinstance(layers, dict) else layers

weights, at = {}, 0
for spec in model["weightSpecs"]:
    q, n = spec["quantization"], int(np.prod(spec["shape"]))
    weights[spec["name"]] = (np.frombuffer(blob, np.uint8, n, at).reshape(spec["shape"]), q["scale"], q["min"])
    at += n
assert at == len(blob)


def plain(name):
    values, scale, low = weights[name]
    return (values * scale + low).astype(np.float32)


def packed(name, *order):
    values, scale, low = weights[name]
    return mb.constexpr_affine_dequantize(quantized_data=np.ascontiguousarray(values.transpose(order)), zero_point=np.uint8(round(-low / scale)),
                                          scale=np.float32(scale), axis=np.int32(0))


def padding(layer):
    return {"pad_type": layer["padding"]} if layer["padding"] == "valid" else {"pad_type": "same"}


@mb.program(input_specs=[mb.TensorSpec(shape=(1, 3, 224, 224))], opset_version=ct.target.iOS16)
def check(image):
    made = {}
    for layer in layers:
        kind, c, name = layer["class_name"], layer["config"], layer["config"]["name"]
        given = [made[n[0]] for n in layer["inbound_nodes"][0]] if layer["inbound_nodes"] else []
        x = given[0] if given else None
        if kind == "InputLayer":
            x = image
        elif kind == "ZeroPadding2D":
            (top, bottom), (left, right) = c["padding"]
            x = mb.pad(x=x, pad=[top, bottom, left, right], mode="constant", constant_val=0.0)
        elif kind == "Conv2D":
            assert not c["use_bias"] and c["activation"] == "linear"
            x = mb.conv(x=x, weight=packed(name + "/kernel", 3, 2, 0, 1), strides=c["strides"], **padding(c))
        elif kind == "DepthwiseConv2D":
            assert not c["use_bias"] and c["activation"] == "linear" and c["depth_multiplier"] == 1
            kernel = packed(name + "/depthwise_kernel", 2, 3, 0, 1)
            x = mb.conv(x=x, weight=kernel, strides=c["strides"], groups=x.shape[1], **padding(c))
        elif kind == "BatchNormalization":
            mean, variance, gamma, beta = (plain(name + "/" + w) for w in ("moving_mean", "moving_variance", "gamma", "beta"))
            x = mb.batch_norm(x=x, mean=mean, variance=variance, gamma=gamma, beta=beta, epsilon=np.float32(c["epsilon"]))
        elif kind == "ReLU":
            assert c["max_value"] == 6
            x = mb.relu6(x=x)
        elif kind == "Add":
            x = mb.add(x=given[0], y=given[1])
        elif kind == "AveragePooling2D":
            x = mb.avg_pool(x=x, kernel_sizes=c["pool_size"], strides=c["strides"], pad_type="valid")
        elif kind == "Flatten":
            assert x.shape[2:] == (1, 1)
            x = mb.reshape(x=x, shape=[1, -1])
        elif kind == "Dense":
            x = mb.linear(x=x, weight=packed(name + "/kernel", 1, 0), bias=plain(name + "/bias"))
            x = mb.relu(x=x) if c["activation"] == "relu" else mb.softmax(x=x, axis=-1, name="scores")
        elif kind != "Dropout":
            raise SystemExit("unknown layer " + kind)
        made[name] = x
    return x


made = ct.convert(check, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS17, compute_precision=ct.precision.FLOAT16,
                  inputs=[ct.ImageType(name="image", shape=(1, 3, 224, 224), scale=1 / 255, color_layout=ct.colorlayout.RGB)])
made.author = "nsfwjs 4.3.0 (MIT), MobileNetV2"
made.short_description = "Drawing, hentai, neutral, porn, sexy."
shutil.rmtree(OUT, ignore_errors=True)
made.save(str(OUT))
