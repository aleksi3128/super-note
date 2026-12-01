import sys, json, numpy as np, onnxruntime as ort
from PIL import Image
from tokenizers import Tokenizer
d = sys.argv[1]
enc = ort.InferenceSession(f"{d}/encoder_model.onnx"); dec = ort.InferenceSession(f"{d}/decoder_model.onnx")
tok = Tokenizer.from_file(f"{d}/tokenizer.json")
def preprocess(path):
    img = Image.open(path).convert("RGB").resize((384, 384), Image.BICUBIC)
    x = np.asarray(img, dtype=np.float32) / 255.0
    x = (x - 0.5) / 0.5
    return x.transpose(2, 0, 1)[None]
def recognize(path, max_len=200):
    hidden = enc.run(None, {"pixel_values": preprocess(path)})[0]
    ids = [1]
    for _ in range(max_len):
        logits = dec.run(None, {"input_ids": np.array([ids], dtype=np.int64), "encoder_hidden_states": hidden})[0]
        nxt = int(logits[0, -1].argmax())
        if nxt == 2: break
        ids.append(nxt)
    return tok.decode(ids[1:], skip_special_tokens=True)
for p in sys.argv[2:]:
    print(p.split("/")[-1], "→", recognize(p))
