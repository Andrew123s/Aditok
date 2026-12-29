"""Mara's voice and her second pair of ears. Both run on the server itself and cost nothing.

    aditok-voice FOLDER      downloads all models (about 270 MB)

The voice is Supertonic 3 (OpenRAIL-M licence). The ears are NVIDIA's German FastConformer
(CC BY 4.0), which writes down endings as they were said. Chinese and Swahili have small Piper
voices of their own, which only the app uses. All are run by sherpa-onnx.
"""

import hashlib
import io
import sys
import tarfile
import threading
import wave
from collections import OrderedDict
from pathlib import Path
from typing import Any

import httpx
import numpy as np

RELEASES = "https://github.com/k2-fsa/sherpa-onnx/releases/download"
VOICE = (
    f"{RELEASES}/tts-models/sherpa-onnx-supertonic-3-tts-int8-2026-05-11.tar.bz2",
    "82fa96f91c4ef8abaae3a14a3f4153facf88bed821d1f7331cec2700f432c427",
)
EARS = (
    f"{RELEASES}/asr-models/sherpa-onnx-nemo-stt_de_fastconformer_hybrid_large_pc-int8.tar.bz2",
    "600de1bd1d27a3e564805e8808ebd2487b949ce14a9e2ecf10aad41527597f6d",
)
EAR_FILES = {"model": "model.int8.onnx", "tokens": "tokens.txt"}
FILES = {
    "duration_predictor": "duration_predictor.int8.onnx",
    "text_encoder": "text_encoder.int8.onnx",
    "vector_estimator": "vector_estimator.int8.onnx",
    "vocoder": "vocoder.int8.onnx",
    "tts_json": "tts.json",
    "unicode_indexer": "unicode_indexer.bin",
    "voice_style": "voice.bin",
}
CHINESE = (
    f"{RELEASES}/tts-models/vits-piper-zh_CN-chaowen-medium-int8.tar.bz2",
    "f5f7c8628427fbb259ea4b7ec1a9a822a0c04e3f267071f0abfa0610371d9e0c",
)
SWAHILI = (
    f"{RELEASES}/tts-models/vits-piper-sw_CD-lanfrica-medium-int8.tar.bz2",
    "eee0eda5a850e21169ebd79105a914d95d4aa34cccc49b417f071f05a0e2fa45",
)
CHINESE_FILES = {
    "zh_CN-chaowen-medium.onnx": "zh-model.onnx",
    **{name: f"zh-{name}" for name in ("tokens.txt", "lexicon.txt")},
    **{name: f"zh-{name}" for name in ("phone.fst", "date.fst", "number.fst")},
}
SWAHILI_FILES = {"sw_CD-lanfrica-medium.onnx": "sw-model.onnx", "tokens.txt": "sw-tokens.txt"}
SPEAKER, SPEED, SLOW = 1, 0.95, 0.7
KEPT = 300


class Voice:
    def __init__(self, folder: Path) -> None:
        self.folder = folder
        self._model: Any = None
        self._lock = threading.Lock()
        self._said: OrderedDict[tuple[str, bool], bytes] = OrderedDict()

    @property
    def ready(self) -> bool:
        return all((self.folder / name).exists() for name in FILES.values())

    def _load(self) -> Any:
        import sherpa_onnx as so  # type: ignore[import-untyped]

        files = {key: str(self.folder / name) for key, name in FILES.items()}
        model = so.OfflineTtsModelConfig(
            supertonic=so.OfflineTtsSupertonicModelConfig(**files), num_threads=4
        )
        return so.OfflineTts(so.OfflineTtsConfig(model=model))

    def say(self, text: str, slow: bool = False) -> bytes:
        """The sentence as a WAV file."""
        key = (text, slow)
        with self._lock:  # one at a time: each already uses every core
            if key in self._said:
                self._said.move_to_end(key)
                return self._said[key]
            import sherpa_onnx as so

            self._model = self._model or self._load()
            how = so.GenerationConfig()
            how.sid, how.num_steps, how.extra = SPEAKER, 6, {"lang": "de"}
            how.speed = SLOW if slow else SPEED
            audio = self._model.generate(text, how)
            sound = self._said[key] = to_wav(np.asarray(audio.samples), audio.sample_rate)
            if len(self._said) > KEPT:
                self._said.popitem(last=False)
            return sound


class Ears:
    """Writes down what was said without a language model that would repair the grammar."""

    def __init__(self, folder: Path) -> None:
        self.folder = folder
        self._model: Any = None
        self._lock = threading.Lock()

    @property
    def ready(self) -> bool:
        return all((self.folder / name).exists() for name in EAR_FILES.values())

    def hear(self, sound: bytes) -> str | None:
        """None if this is not a plain WAV file."""
        try:
            with wave.open(io.BytesIO(sound)) as file:
                if file.getsampwidth() != 2:
                    return None
                samples = np.frombuffer(file.readframes(file.getnframes()), "<i2")
                samples = samples[:: file.getnchannels()].astype(np.float32) / 32768
                rate = file.getframerate()
        except (wave.Error, EOFError, ValueError):
            return None
        with self._lock:
            if not self._model:
                import sherpa_onnx as so

                files = {key: str(self.folder / name) for key, name in EAR_FILES.items()}
                self._model = so.OfflineRecognizer.from_nemo_ctc(**files, num_threads=4)
            stream = self._model.create_stream()
            stream.accept_waveform(rate, samples)
            self._model.decode_stream(stream)
            return str(stream.result.text).strip()


def to_wav(samples: Any, rate: int) -> bytes:
    # A short silence first, because some devices swallow the start of a sound.
    samples = np.concatenate([np.zeros(rate // 8), samples, np.zeros(rate // 8)])
    out = io.BytesIO()
    with wave.open(out, "wb") as file:
        file.setnchannels(1)
        file.setsampwidth(2)
        file.setframerate(rate)
        file.writeframes((np.clip(samples, -1, 1) * 32767).astype("<i2").tobytes())
    return out.getvalue()


def install(folder: Path, source: str, sha256: str, names: dict[str, str]) -> None:
    """Unpacks some files of a download and gives them the names the app looks for."""
    packed = httpx.get(source, follow_redirects=True, timeout=600).raise_for_status().content
    if hashlib.sha256(packed).hexdigest() != sha256:
        sys.exit(f"{source} is not the expected file. It was not installed.")
    with tarfile.open(fileobj=io.BytesIO(packed)) as archive:
        for member in archive:
            name = Path(member.name).name
            content = archive.extractfile(member)
            if content and name in names:
                (folder / names[name]).write_bytes(content.read())


def main() -> None:
    folder = Path(sys.argv[1])
    folder.mkdir(parents=True, exist_ok=True)
    install(folder, *VOICE, {n: n for n in (*FILES.values(), "LICENSE", "README.md")})
    install(folder, *EARS, {n: n for n in EAR_FILES.values()})
    install(folder, *CHINESE, CHINESE_FILES)
    install(folder, *SWAHILI, SWAHILI_FILES)
    print(f"Voice and ears installed in {folder}")


if __name__ == "__main__":
    main()
