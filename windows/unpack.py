"""Unpacks the PostgreSQL programs: python unpack.py JAR FOLDER"""

import io
import sys
import tarfile
import zipfile

jar, folder = sys.argv[1:]
with zipfile.ZipFile(jar) as outer:
    inner = io.BytesIO(outer.read("postgres-windows-x86_64.txz"))
with tarfile.open(fileobj=inner) as files:
    files.extractall(folder, filter="data")
