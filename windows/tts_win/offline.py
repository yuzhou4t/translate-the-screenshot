"""Pin the translation weights, install only the files needed by the CPU engine."""

import hashlib
import os
import re
import shutil
import tempfile
import threading
import urllib.request
import zipfile
from functools import lru_cache
from pathlib import Path

from .config import UserError
from .storage import exclusive

PACKS = {
    "en_zh": ("英 → 中", "1_9", "433e7c4f034d87fbe2353161e05f18646d7999452f801a4e1f0378522b9850ab", 67),
    "zh_en": ("中 → 英", "1_9", "62e7af5a3a48b530e47b7b3e5c78c2de79073ecd815750d2bf3ab35b4a67da2d", 71),
    "ja_en": ("日 → 英", "1_1", "623e3477959a815eb0a5ef53e09079ae8f1f9d3bbcd230473baf28c03fb83335", 112),
    "ko_en": ("韩 → 英", "1_1", "6da8f3db6ca40f42b1875570a1c06856f6e17c7ef62845d85de217ba548c1471", 113),
}
_LOAD = threading.Lock()


def installed(folder, pair):
    return all(
        (Path(folder) / pair / part).is_file()
        for part in ("sentencepiece.model", "model/model.bin", ".ready")
    )


def install(folder, pair, archive=None):
    folder = Path(folder)
    _, version, checksum, _ = PACKS[pair]
    with exclusive(folder / (pair + ".lock")):
        if installed(folder, pair):
            return
        with tempfile.TemporaryDirectory(dir=folder) as tmp:
            if archive is None:
                archive = Path(tmp) / "package.zip"
                url = f"https://argos-net.com/v1/translate-{pair}-{version}.argosmodel"
                with urllib.request.urlopen(url, timeout=60) as response, archive.open("wb") as out:
                    while part := response.read(256 * 1024):
                        out.write(part)
                        if out.tell() > 160 * 1024**2:
                            raise UserError("语言包大小异常，已停止安装。")
            with Path(archive).open("rb") as stream:
                if hashlib.file_digest(stream, "sha256").hexdigest() != checksum:
                    raise UserError("语言包校验失败，未安装。请重新下载官方文件。")
                target = Path(tmp) / "weights"
                with zipfile.ZipFile(stream) as z:
                    for item in z.infolist():
                        name = item.filename.partition("/")[2]
                        if name not in {
                            "sentencepiece.model",
                            "model/model.bin",
                            "model/config.json",
                            "model/shared_vocabulary.json",
                            "model/shared_vocabulary.txt",
                            "metadata.json",
                            "README.md",
                            "LICENSE",
                        }:
                            continue
                        file = target / name
                        file.parent.mkdir(exist_ok=True, parents=True)
                        with file.open("wb") as out, z.open(item) as data:
                            shutil.copyfileobj(data, out)
                (target / ".ready").write_text(checksum, encoding="ascii")
                os.rename(target, folder / pair)


@lru_cache(maxsize=2)
def _engine(folder, pair):
    import ctranslate2
    import sentencepiece

    base = Path(folder) / pair
    # SentencePiece's Windows C++ file opener does not support all Unicode profiles.
    sp = sentencepiece.SentencePieceProcessor(model_proto=(base / "sentencepiece.model").read_bytes())
    weights = base / "model"
    model = ctranslate2.Translator(
        pair,
        files={f.name: f.read_bytes() for f in weights.iterdir() if f.is_file()},
        device="cpu",
        compute_type="auto",
        inter_threads=1,
        intra_threads=3,
    )
    return sp, model


def route(source, target):
    src, dst = source.split("-")[0], target.split("-")[0]
    if src == dst:
        return []
    pairs = [src + "_" + dst] if "en" in (src, dst) else [src + "_en", "en_" + dst]
    if any(p not in PACKS for p in pairs):
        raise UserError("暂未内置此离线语言组合。请在设置中检查翻译方向。")
    return pairs


def translate(folder, text, source, target, check):
    pairs = route(source, target)
    missing = [PACKS[p][0] for p in pairs if not installed(folder, p)]
    if missing:
        raise UserError("请先在“设置 → 离线语言包”安装 " + "、".join(missing) + "。内容未上传。")
    for pair in pairs:
        check()
        with _LOAD:
            sp, model = _engine(folder, pair)
        result = []
        for paragraph in text.split("\n"):
            phrases = []
            for sentence in re.split(r"(?<=[。！？])|(?<=[.!?])\s+", paragraph):
                tokens = sp.encode(sentence, out_type=str)
                for offset in range(0, len(tokens), 192):
                    check()
                    pred = model.translate_batch(
                        [tokens[offset : offset + 192]], beam_size=3, max_decoding_length=400
                    )
                    decoded = "".join(pred[0].hypotheses[0]).replace("▁", " ").strip()
                    if not decoded or "<unk>" in decoded:
                        raise UserError("离线语言包遇到无法翻译的词，已保留原文。")
                    phrases.append(decoded)
            result.append(("" if pair.endswith("_zh") else " ").join(phrases))
        text = "\n".join(result)
    return text
