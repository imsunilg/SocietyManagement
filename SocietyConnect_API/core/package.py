"""Builds one ZIP that holds the project and a copy of the current database, ready for another computer."""
import fnmatch
import os
import zipfile
from datetime import datetime
from pathlib import Path

from django.conf import settings

from core import db, snapshot

FOLDERS = ("SocietyConnect_API", "SocietyConnect_DB", "SocietyConnect_WEB", "SocietyConnect_DOC", "scripts")
ROOT_FILES = ("*.bat", "*.ps1", "README.md", ".gitignore", ".gitattributes")
# installed or generated content, and anything that may hold a secret of this computer
SKIP_FOLDERS = {".git", ".venv", "node_modules", "dist", ".run", "__pycache__", "media", "logs", ".vscode",
                "DemoImages", "snapshot"}
SKIP_FILES = (".env", ".env.*", "*.pem", "*.key", "*.pyc", "*.log", "*.dump", "*credentials*.json", "Prompt_*.md", "~$*")

NOTE = """SocietyConnect - setup on this computer

1. Before extracting: right-click the ZIP file, choose Properties, tick "Unblock" if it is shown, press OK.
2. Extract the ZIP to a short folder such as C:\\SocietyConnect.
3. Double-click setup.bat and answer the questions (PostgreSQL password and port).
   Python, Node.js and PostgreSQL are installed for you if missing. Internet access is needed the first time.
4. The application opens at http://localhost:5173. Next time, double-click start.bat.

Database only:  setup-database.bat
Full guide:     SocietyConnect_DOC\\NEW_COMPUTER_SETUP.md

PRIVATE: this package contains the database, including personal details, password hashes and the key that
decrypts identity numbers. Share it only with people who may see that data.
"""


def _wanted(name):
    return name == ".env.example" or not any(fnmatch.fnmatch(name, pattern) for pattern in SKIP_FILES)


def project_files(root):
    for pattern in ROOT_FILES:
        yield from sorted(p for p in root.glob(pattern) if p.is_file())
    for folder in FOLDERS:
        for current, folders, files in os.walk(root / folder):
            folders[:] = sorted(f for f in folders if f not in SKIP_FOLDERS)
            yield from (Path(current) / name for name in sorted(files) if _wanted(name))


def build(output_folder=None):
    """Returns (zip path, database manifest)."""
    root = settings.BASE_DIR.parent
    output_folder = Path(output_folder or root / "SocietyConnect_Package")
    output_folder.mkdir(parents=True, exist_ok=True)
    folder = snapshot.default_folder()
    manifest = snapshot.export(folder)

    password = db.config()["password"]
    secrets = [s.encode() for s in (f"Password={password}" if password else "", settings.SECRET_KEY) if s]
    target = output_folder / f"SocietyConnect_Setup_{datetime.now():%Y%m%d_%H%M%S}.zip"
    partial = target.with_suffix(".part")
    with zipfile.ZipFile(partial, "w", zipfile.ZIP_DEFLATED) as archive:
        for path in project_files(root):
            data = path.read_bytes()
            relative = path.relative_to(root).as_posix()
            if any(secret in data for secret in secrets):
                raise snapshot.SnapshotError(
                    f"{relative} contains this computer's database password or secret key. Remove it and try again.")
            if path.suffix.lower() in (".bat", ".ps1"):  # Windows scripts need Windows line endings
                data = data.replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")
            archive.writestr(f"SocietyConnect/{relative}", data)
        for name in (snapshot.DUMP, snapshot.FILES, snapshot.MANIFEST):
            archive.write(folder / name, f"SocietyConnect/SocietyConnect_DB/snapshot/{name}")
        archive.writestr("SocietyConnect/READ-ME-FIRST.txt", NOTE.replace("\n", "\r\n"))
    os.replace(partial, target)
    return target, manifest
