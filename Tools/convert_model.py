"""Convert the MVSep Mega 53 checkpoint into the file MuseEQ loads.

usage: python convert_model.py mega.ckpt mega.yaml ~/Library/Application\\ Support/MuseEQ/Models/mega53.safetensors

Needs torch and pyyaml. Per-sound weights are stacked by frequency band, and every matrix is stored
ready for `input x matrix`.
"""
import json, os, struct, sys
import torch, yaml


class Loader(yaml.SafeLoader):
    pass


Loader.add_constructor("tag:yaml.org,2002:python/tuple", lambda l, n: tuple(l.construct_sequence(n)))
source, config, target = sys.argv[1:4]
cfg = yaml.load(open(config), Loader)
sd = torch.load(source, map_location="cpu", weights_only=True)
sd = sd.get("state_dict", sd.get("state", sd))
bands, sounds = cfg["model"]["freqs_per_bands"], cfg["training"]["instruments"]
out = {}
for i in range(cfg["model"]["depth"]):
    for j, axis in enumerate(("time", "freq")):
        a, f, n = f"layers.{i}.{j}.layers.0.0.", f"layers.{i}.{j}.layers.0.1.net.", f"{axis}{i}."
        out |= {n + "rope": sd[a + "rotary_embed.freqs"], n + "norm": sd[a + "norm.gamma"],
                n + "qkv": sd[a + "to_qkv.weight"].T, n + "gate": sd[a + "to_gates.weight"].T,
                n + "gateBias": sd[a + "to_gates.bias"], n + "out": sd[a + "to_out.0.weight"].T,
                n + "ffNorm": sd[f + "0.gamma"], n + "ff1": sd[f + "1.weight"].T, n + "ff1Bias": sd[f + "1.bias"],
                n + "ff2": sd[f + "4.weight"].T, n + "ff2Bias": sd[f + "4.bias"]}
out["norm"] = sd["final_norm.gamma"]
for b in range(len(bands)):
    s = f"band_split.to_features.{b}."
    out |= {f"split{b}.norm": sd[s + "0.gamma"], f"split{b}.w": sd[s + "1.weight"].T, f"split{b}.b": sd[s + "1.bias"]}
    m = [f"mask_estimators.{k}.to_freqs.{b}.0." for k in range(len(sounds))]
    out |= {f"mask{b}.w1": torch.stack([sd[k + "0.weight"].T for k in m]), f"mask{b}.b1": torch.stack([sd[k + "0.bias"] for k in m])[:, None],
            f"mask{b}.w2": torch.stack([sd[k + "2.weight"].T for k in m]), f"mask{b}.b2": torch.stack([sd[k + "2.bias"] for k in m])[:, None]}
assert sum(v.numel() for v in out.values()) == sum(v.numel() for v in sd.values()), "some weights were not converted"

header, offset = {"__metadata__": {"sounds": json.dumps(sounds), "bands": json.dumps(list(bands)), "layers": str(cfg["model"]["depth"])}}, 0
for k, v in out.items():
    size = v.numel() * 2
    header[k] = {"dtype": "F16", "shape": list(v.shape), "data_offsets": [offset, offset + size]}
    offset += size
text = json.dumps(header).encode()
text += b" " * (-len(text) % 8)
os.makedirs(os.path.dirname(target), exist_ok=True)
with open(target + ".part", "wb") as f:
    f.write(struct.pack("<Q", len(text)) + text)
    for v in out.values():
        f.write(v.half().contiguous().numpy().tobytes())
os.replace(target + ".part", target)
print(f"{target}: {offset / 1e9:.2f} GB, {len(sounds)} sounds")
