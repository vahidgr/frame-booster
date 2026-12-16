# AMT-S weights: licence and provenance

File: `weights/amt-s.pth`
SHA-256: `b0e5999aa804efb851936b6fe949281725e2f4820876fecc0103874ce41ed85d`

## Licence

The Hugging Face model card for these weights (https://huggingface.co/lalala125/AMT) states
**CC BY-NC-SA 4.0** (Attribution-NonCommercial-ShareAlike 4.0 International). The full text is in
`licenses/CC-BY-NC-SA-4.0.txt`.

The AMT code in this directory is licensed under **CC BY-NC 4.0** (`LICENSE`, `licenses/CC-BY-NC-4.0.txt`).
The two licences differ; the authors have not stated which one covers the weights. Until they do, treat the
weights as CC BY-NC-SA 4.0, the stricter reading for sharing (ShareAlike).

## Source

The weights were downloaded from the Google Drive link in the AMT README
(https://github.com/MCG-NKU/AMT, file id 1WmOKmQmd6pnLpID8EpUe-TddFpJuavrL), the authors' official release. The
file loads into the AMT-S network in `networks/AMT-S.py` with every key matched (strict loading).

## Converted models

The `AMT_S_*.mlpackage` models in `sdk/models/` and `frame-booster-app/` are Core ML conversions of these weights, one per size
(made with `sdk/tools/export_amt_coreml.py`, which patches the correlation layer so Core ML accepts it). It is a
derivative of the weights and carries the same CC BY-NC-SA 4.0 terms.

## Attribution

AMT: All-Pairs Multi-Field Transforms for Efficient Frame Interpolation. Zhen Li, Zuo-Liang Zhu, Ling-Hao Han,
Qibin Hou, Chun-Le Guo, Ming-Ming Cheng. CVPR 2023. Code: https://github.com/MCG-NKU/AMT. Changes made here:
the Core ML export only (no change to the network code in this directory).
