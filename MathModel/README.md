# Modèle de reconnaissance des formules

`Super Note/Math/MathEncoder.mlpackage` et `MathDecoder.mlpackage` viennent de
[Pix2Text-MFR 1.5](https://huggingface.co/breezedeus/pix2text-mfr-1.5) (licence MIT),
convertis d'ONNX en Core ML sans réentraînement.

## Sources (vérifiées par SHA-256)

| Fichier | SHA-256 |
| --- | --- |
| `encoder_model.onnx` | `080a3f660f08bc9ebcacdd96e34be6b6400f8c7e62d7cd0dd8251badc37f610b` |
| `decoder_model.onnx` | `917deb98e91a0453c5f234f58a0f32f9fb037de8527c7eb4ed394daf9e692f2a` |

## Reconvertir

```sh
uv venv --python 3.12 .venv
uv pip install --python .venv/bin/python torch==2.5.1 coremltools==8.3.0 onnx==1.17.0 \
    onnx2torch==1.5.15 onnxruntime==1.20.1 tokenizers==0.21.0 numpy==1.26.4 pillow==11.0.0
# Télécharger les fichiers du modèle dans <dossier> (encoder/decoder ONNX, tokenizer.json…)
.venv/bin/python -I convert.py <dossier> <sortie>          # ONNX → PyTorch → Core ML, comparé à onnxruntime
.venv/bin/python -I compare.py <dossier> <sortie> img.png  # lecture complète avec Core ML
```

- Encodeur : image 1×3×384×384 (RVB, (x/255 − 0,5)/0,5) → `hidden` (1×578×384), float16.
- Décodeur : modèle multifonction `decoder_32/64/128/256` (longueurs fixes, poids
  partagés), entrées `input_ids` (int32, complétés par 0) et `encoder_hidden_states`,
  sortie `logits` (1×n×1868). Les longueurs variables échouent à l'exécution.
- `MathVocabulary.json` : jetons du `tokenizer.json` (BPE au niveau des octets), par identifiant.
- Dans le simulateur, Core ML doit tourner sur le CPU (le chemin GPU y donne des valeurs fausses).
