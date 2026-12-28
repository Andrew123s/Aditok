"""How words sound, written down while the courses are built. The app only carries the result.

IPA comes from eSpeak NG. For scripts a beginner cannot read yet there is a reading in Latin
letters too: from dictionaries for Japanese and Chinese, and by rule for the others.
"""

import ctypes
import re
from functools import cache
from typing import Any

from aditok.course import Part, Readings

IPA = {"en": "gmw/en", "de": "de", "fr": "fr", "es": "es", "cs": "cs", "it": "it"} | {
    "pt": "roa/pt-BR",
    "nl": "nl",
    "ko": "ko",
    "ar": "ar",
    "ru": "ru",
    "tr": "tr",
    "hi": "hi",
    "sw": "sw",
}
_CYRILLIC = dict(
    zip(
        "абвгдеёжзийклмнопрстуфхцчшщъыьэюя",
        "a b v g d e yo zh z i y k l m n o p r s t u f kh ts ch sh shch - y ' e yu ya".split(),
        strict=True,
    )
) | {"ъ": ""}
_ARABIC = {
    **{"ا": "a", "أ": "ʾ", "إ": "ʾ", "آ": "ʾā", "ء": "ʾ", "ئ": "ʾ", "ؤ": "ʾ", "ب": "b", "ت": "t"},
    **{"ث": "th", "ج": "j", "ح": "ḥ", "خ": "kh", "د": "d", "ذ": "dh", "ر": "r", "ز": "z"},
    **{"س": "s", "ش": "sh", "ص": "ṣ", "ض": "ḍ", "ط": "ṭ", "ظ": "ẓ", "ع": "ʿ", "غ": "gh"},
    **{"ف": "f", "ق": "q", "ك": "k", "ل": "l", "م": "m", "ن": "n", "ه": "h", "و": "w"},
    **{"ي": "y", "ى": "ā", "ة": "a"},
}
_SHORT = {"\u064e": "a", "\u064f": "u", "\u0650": "i", "\u0652": ""}
_SHORT |= {"\u064b": "an", "\u064c": "un", "\u064d": "in"}
_DOUBLE = "\u0651"
_HINDI = {
    **dict(zip("अआइईउऊऋएऐओऔ", "a ā i ī u ū ri e ai o au".split(), strict=True)),
    **dict(
        zip(
            "कखगघङचछजझञटठडढणतथदधनपफबभमयरलवशषसह",
            "k kh g gh n ch chh j jh n ṭ ṭh ḍ ḍh ṇ t th d dh n p ph b bh m"
            " y r l v sh sh s h".split(),
            strict=True,
        )
    ),
}
_KANA = dict(
    zip(
        "アイウエオカキクケコサシスセソタチツテトナニヌネノハヒフヘホマミムメモヤユヨラリルレロワヲン"
        "ガギグゲゴザジズゼゾダヂヅデドバビブベボパピプペポヴ",
        "a i u e o ka ki ku ke ko sa shi su se so ta chi tsu te to na ni nu ne no ha hi fu he ho"
        " ma mi mu me mo ya yu yo ra ri ru re ro wa o ñ ga gi gu ge go za ji zu ze zo da ji zu"
        " de do ba bi bu be bo pa pi pu pe po vu".split(),
        strict=True,
    )
)
_SMALL = dict(zip("ァィゥェォャュョ", "a i u e o ya yu yo".split(), strict=True))
_LONG = dict(zip("aiueo", "āīūēō", strict=True))
# Where the dictionary picks a stiff or a wrong reading.
_SAID = {
    "私": "わたし",
    "明日": "あした",
    "お父さん": "おとうさん",
    "七時": "しちじ",
    "何時": "なんじ",
} | {
    **{"曜日": "ようび", "何も": "なにも", "何か": "なにか", "何 を": "なに を", "何を": "なにを"},
    **{"他 に": "ほか に", "正義": "せいぎ", "節": "せつ", "書き留め": "かきとめ"},
}
_STOPS = {"、": ",", "。": ".", "？": "?", "！": "!", "：": ":", "「": "", "」": "", "・": " "}
_SIGNS = dict(zip("ािीुूृेैोौ", "ā i ī u ū ri e ai o au".split(), strict=True)) | {"ॉ": "o"}


@cache
def _espeak() -> Any:
    import espeakng_loader as found  # type: ignore[import-not-found, import-untyped, unused-ignore]

    lib = ctypes.cdll.LoadLibrary(found.get_library_path())
    lib.espeak_Initialize.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_char_p, ctypes.c_int]
    lib.espeak_SetVoiceByName.argtypes = [ctypes.c_char_p]
    lib.espeak_Initialize(1, 0, str(found.get_data_path()).encode(), 0)
    lib.espeak_TextToPhonemes.restype = ctypes.c_char_p
    pointer = ctypes.POINTER(ctypes.c_char_p)
    lib.espeak_TextToPhonemes.argtypes = [pointer, ctypes.c_int, ctypes.c_int]
    return lib


def ipa(text: str, code: str) -> str:
    lib = _espeak()
    if lib.espeak_SetVoiceByName(IPA[code].encode()):
        raise ValueError(f"eSpeak NG has no voice for {code}")
    rest, found = ctypes.c_char_p(text.encode()), []
    while rest.value:
        found.append((lib.espeak_TextToPhonemes(ctypes.byref(rest), 1, 2) or b"").decode())
    return re.sub(r"\([a-z-]+\)|-", "", " ".join(found)).strip()


def arabic(text: str) -> str:
    """Only for words written with their vowels."""
    text = re.sub(f"([\u064b-\u0650]){_DOUBLE}", rf"{_DOUBLE}\1", text)
    out: list[str] = []
    last = ""
    for n, sign in enumerate(text):
        after = text[n + 1 : n + 2]
        if sign == "ا" and after in _SHORT and last in ("", " "):
            last = sign
            continue
        if sign == _DOUBLE:
            at = len(out) - 1
            while at > 0 and out[at] in ("a", "i", "u", "an"):
                at -= 1
            out.insert(at, out[at])
        elif sign in _SHORT:
            out.append(_SHORT[sign])
        elif sign == "ا" and last == "\u064b":
            pass
        elif (sign, last) in (("ا", "\u064e"), ("و", "\u064f"), ("ي", "\u0650")) and (
            after not in _SHORT or after == "\u0652"
        ):
            out[-1] = {"ا": "ā", "و": "ū", "ي": "ī"}[sign]
        elif sign == "ا" and last not in ("", " "):
            out.append("ā")
        elif sign == "ى" and last == "\u064e":
            out[-1] = "ā"
        elif sign == "ا" and after == "ل":
            out.append("a")
        elif sign == "ة":
            if out and out[-1] == "a":
                out.pop()
            out.append("a")
        else:
            out.append(_ARABIC.get(sign, sign if sign.isspace() else ""))
        last = sign
    return "".join(out)


def hindi(text: str) -> str:
    words = []
    for word in text.split():
        out: list[str] = []
        for n, sign in enumerate(word):
            after = word[n + 1 : n + 2]
            if sign in _SIGNS:
                out.append(_SIGNS[sign])
            elif sign in "ंँ":
                out.append("n")
            elif sign == "़" or sign == "्":
                continue
            elif sign in _HINDI:
                follows = word[n + 2 : n + 3] if after == "़" else after
                end = n + (2 if after == "़" else 1) >= len(word)
                vowel = sign in "अआइईउऊऋएऐओऔ" or follows == "्" or follows in _SIGNS
                letter = {"ड": "ṛ", "ढ": "ṛh", "ज": "z", "फ": "f"}.get(sign) if after == "़" else ""
                silent = vowel or (end and len(word) > 1)
                out.append((letter or _HINDI[sign]) + ("" if silent else "a"))
        words.append("".join(out))
    return " ".join(words)


@cache
def _words() -> Any:
    import fugashi  # type: ignore[import-not-found, import-untyped, unused-ignore]

    return fugashi.Tagger()


def romaji(kana: str) -> str:
    """Katakana as a dictionary writes the sound: トーキョー is tōkyō."""
    out = ""
    for sign in kana:
        if sign == "ー":
            out = out[:-1] + _LONG.get(out[-1:], out[-1:])
        elif sign in _SMALL and out:
            stem, vowel = out[:-1], _SMALL[sign]
            if stem.endswith(("sh", "ch", "j")):
                vowel = vowel.removeprefix("y")
            out = stem + vowel
        else:
            sound = _KANA.get(sign, sign)
            out += "'" + sound if out.endswith("ñ") and sound[0] in "aiueoy" else sound
    out = re.sub("ッ(ch)", r"t\1", out)
    out = re.sub("ッ(.)", r"\1\1", out)
    return out.replace("ッ", "").replace("ñ", "n")


def japanese(text: str) -> str:
    if text == "何":
        return "nani"
    for written, said in _SAID.items():
        text = text.replace(written, said)
    kana = ""
    for word in _words()(text):
        if word.white_space and kana:
            kana += " "
        if word.surface in _STOPS:
            kana = kana.rstrip() + _STOPS[word.surface]
            continue
        spoken = word.feature.pron or word.surface
        written = word.feature.kana or spoken
        if len(written) == len(spoken):  # a long e or i is spelled out: sensei, chiisai
            spoken = "".join(
                "イ" if (long, sign) == ("ー", "イ") else long
                for long, sign in zip(spoken, written, strict=True)
            )
        kana += spoken
    return re.sub(r"([,.?!:]) *(?=\w)", r"\1 ", romaji(kana)).strip()


def latin(text: str, code: str) -> str:
    """The word or sentence in Latin letters. Empty for languages that use them already."""
    if code == "ja":
        return japanese(text)
    if code == "zh":
        from pypinyin import Style, lazy_pinyin
        from pypinyin.contrib.tone_convert import to_tone

        marked = [
            "".join(
                to_tone(x)
                for x in lazy_pinyin(word, style=Style.TONE3, neutral_tone_with_five=False)
            )
            for word in text.split()
        ]
        return " ".join(marked)
    if code == "ko":
        from korean_romanizer.romanizer import (  # type: ignore[import-not-found, import-untyped, unused-ignore]
            Romanizer,
        )

        return str(Romanizer(text).romanize())
    if code == "ru":
        return "".join(_CYRILLIC.get(c, c) for c in text.lower())
    if code == "ar":
        return arabic(text) if any(c in _SHORT for c in text) else ""
    return hindi(text) if code == "hi" else ""


def readings(code: str) -> Readings:
    def read(text: str) -> Part:
        sound, letters = ipa(text, code) if code in IPA else "", latin(text, code)
        return ({"ipa": sound} if sound else {}) | ({"latin": letters} if letters else {})

    return read
