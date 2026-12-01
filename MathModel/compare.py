import sys, time, numpy as np, coremltools as ct
from PIL import Image
from tokenizers import Tokenizer
d, m = sys.argv[1], sys.argv[2]
enc = ct.models.MLModel(f"{m}/MathEncoder.mlpackage")
decs = {n: ct.models.MLModel(f"{m}/MathDecoder.mlpackage", function_name=f"decoder_{n}") for n in (32, 64, 128, 256)}
tok = Tokenizer.from_file(f"{d}/tokenizer.json")
def preprocess(path):
    img = Image.open(path).convert("RGB").resize((384, 384), Image.BICUBIC)
    x = (np.asarray(img, dtype=np.float32) / 255.0 - 0.5) / 0.5
    return x.transpose(2, 0, 1)[None]
for p in sys.argv[3:]:
    t0 = time.time()
    h = enc.predict({"pixel_values": preprocess(p)})["hidden"]
    ids = [1]
    for _ in range(200):
        n = next(b for b in (32, 64, 128, 256) if b >= len(ids))
        padded = np.array([ids + [0] * (n - len(ids))], dtype=np.int32)
        nxt = int(decs[n].predict({"input_ids": padded, "encoder_hidden_states": h})["logits"][0, len(ids) - 1].argmax())
        if nxt == 2: break
        ids.append(nxt)
    print(p.split("/")[-1], f"{time.time()-t0:.2f}s →", tok.decode(ids[1:], skip_special_tokens=True))
