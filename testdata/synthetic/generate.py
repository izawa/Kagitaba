"""架空の入力だけを生成する。AES の暗号化には OpenSSL CLI を使う。"""
import base64
import hashlib
import json
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parent / "input"
data = root / "data" / "default"
data.mkdir(parents=True, exist_ok=True)
secret = bytes(range(256)) * 4
salt = b"testonly"
password = "架空の合言葉".encode()


def encrypt(plain, key, iv):
    result = subprocess.run(
        ["openssl", "enc", "-aes-128-cbc", "-K", key.hex(), "-iv", iv.hex()],
        input=plain, capture_output=True, check=True,
    )
    return b"Salted__" + salt + result.stdout


def envelope(plain):
    key = hashlib.md5(secret + salt).digest()
    iv = hashlib.md5(key + secret + salt).digest()
    return encrypt(plain, key, iv)


def encoded(binary):
    return base64.b64encode(binary).decode("ascii")


def save(name, obj):
    (data / name).write_text(json.dumps(obj, ensure_ascii=False) + "\n", encoding="utf-8")


derived = hashlib.pbkdf2_hmac("sha1", password, salt, 1000, 32)
entry = {"identifier": "example-key", "data": encoded(encrypt(secret, derived[:16], derived[16:])),
         "validation": encoded(envelope(secret)), "iterations": 1000}
save("encryptionKeys.js", {"SL5": entry["identifier"], "list": [entry]})
rows = []
for i, category in enumerate(["webforms.WebForm", "securenotes.SecureNote", "software.License",
                              "wallet.financial.CreditCard", "identities.Identity", "example.Custom"], 1):
    uid = f"{i:032X}"
    detail = {"notesPlain": "架空の一行目\n二行目", "future": {"number": 9007199254740993},
              "fields": [{"name": "example", "value": "架空の値"}]}
    record = {"uuid": uid, "typeName": category, "title": "架空の標題", "futureOuter": [1, 2],
              "encrypted": encoded(envelope(json.dumps(detail, ensure_ascii=False).encode()))}
    save(uid + ".1password", record)
    rows.append([uid, category, record["title"], "", 0, "", 0, "Y" if i == 2 else "N"])
save("contents.js", rows)
save("sample.def", {"label": "架空の定義"})
folder = root / "a" / "default" / "files" / rows[0][0]
folder.mkdir(parents=True, exist_ok=True)
(folder / f"{7:032X}").write_bytes(envelope(b"synthetic attachment\x00\xff"))
