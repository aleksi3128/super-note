import sys, numpy as np, torch, onnx, onnxruntime as ort, coremltools as ct
from onnx2torch import convert
from coremltools.converters.mil.frontend.torch.torch_op_registry import register_torch_op
from coremltools.converters.mil.frontend.torch.ops import _get_inputs, promote_input_dtypes
from coremltools.converters.mil import Builder as mb

@register_torch_op(override=False)
def less(context, node):
    x, y = promote_input_dtypes(_get_inputs(context, node, expected=2))
    context.add(mb.less(x=x, y=y, name=node.name))
d, out = sys.argv[1], sys.argv[2]
torch.manual_seed(0)

enc_t = convert(onnx.load(f"{d}/encoder_model.onnx")).eval()
for p in []: pass
dec_t = convert(onnx.load(f"{d}/decoder_model.onnx")).eval()
x = torch.randn(1, 3, 384, 384)
ids = torch.tensor([[1, 45, 300, 12, 7] + [0] * 27], dtype=torch.int64)

# 1. ONNX → PyTorch : mêmes sorties qu'onnxruntime.
enc_o = ort.InferenceSession(f"{d}/encoder_model.onnx"); dec_o = ort.InferenceSession(f"{d}/decoder_model.onnx")
with torch.no_grad():
    h_t = enc_t(x)
    l_t = dec_t(ids, h_t)
h_o = enc_o.run(None, {"pixel_values": x.numpy()})[0]
l_o = dec_o.run(None, {"input_ids": ids.numpy(), "encoder_hidden_states": h_o})[0]
print("torch vs onnx: enc", float(np.abs(h_t.numpy() - h_o).max()), "dec", float(np.abs(l_t.numpy() - l_o).max()))

class Encoder(torch.nn.Module):
    def __init__(s, m): super().__init__(); s.m = m
    def forward(s, pixel_values): return s.m(pixel_values)
class Decoder(torch.nn.Module):
    """Logits de chaque position ; la séquence est complétée par du remplissage
    (le décodeur est causal : une position ne voit pas celles qui suivent)."""
    def __init__(s, m): super().__init__(); s.m = m
    def forward(s, input_ids, encoder_hidden_states):
        return s.m(input_ids, encoder_hidden_states)

with torch.no_grad():
    enc_tr = torch.jit.trace(Encoder(enc_t), x)
    dec_tr = torch.jit.trace(Decoder(dec_t), (ids.to(torch.int32), h_t))

# 2. PyTorch → Core ML (ML Program, float16, iOS 17).
enc_ml = ct.convert(enc_tr, inputs=[ct.TensorType(name="pixel_values", shape=(1, 3, 384, 384))],
                    outputs=[ct.TensorType(name="hidden")], minimum_deployment_target=ct.target.iOS17,
                    compute_precision=ct.precision.FLOAT16)
# Décodeur : une fonction par longueur fixe (32, 64, 128, 256), poids partagés.
import shutil, os
lengths = [32, 64, 128, 256]
parts = []
for n in lengths:
    ids_n = torch.tensor([[1] + [0] * (n - 1)], dtype=torch.int32)
    with torch.no_grad():
        tr = torch.jit.trace(Decoder(dec_t), (ids_n, h_t))
    part = ct.convert(tr, inputs=[
            ct.TensorType(name="input_ids", shape=(1, n), dtype=np.int32),
            ct.TensorType(name="encoder_hidden_states", shape=tuple(h_t.shape))],
        outputs=[ct.TensorType(name="logits")], minimum_deployment_target=ct.target.iOS18,
        compute_precision=ct.precision.FLOAT16)
    path = f"{out}/decoder_{n}.mlpackage"
    part.save(path)
    parts.append((n, path))
desc = ct.utils.MultiFunctionDescriptor()
for n, path in parts:
    desc.add_function(path, src_function_name="main", target_function_name=f"decoder_{n}")
desc.default_function_name = "decoder_32"
ct.utils.save_multifunction(desc, f"{out}/MathDecoder.mlpackage")
for n, path in parts: shutil.rmtree(path)
dec_ml = ct.models.MLModel(f"{out}/MathDecoder.mlpackage", function_name="decoder_32")
enc_ml.short_description = "Pix2Text-MFR 1.5 (MIT, breezedeus) : encodeur DeiT, image 384×384 → états cachés"
enc_ml.save(f"{out}/MathEncoder.mlpackage")

# 3. Core ML vs onnxruntime.
h_ml = enc_ml.predict({"pixel_values": x.numpy()})["hidden"]
l_ml = dec_ml.predict({"input_ids": ids.numpy().astype(np.int32)[:, :32], "encoder_hidden_states": h_ml})["logits"]
print("coreml vs onnx: enc", float(np.abs(h_ml - h_o).max()), "| dec argmax same:", bool((l_ml[0, :5].argmax(-1) == l_o[0, :5].argmax(-1)).all()),
      "max diff", float(np.abs(l_ml[0, :5] - l_o[0, :5]).max()), "shape", h_t.shape)
