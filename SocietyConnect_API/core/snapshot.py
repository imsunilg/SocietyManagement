"""Copies the current database to another computer.

    export()   writes SocietyConnect_DB/snapshot: a pg_dump of the database, the uploaded files it refers to
               and the few settings needed to read the data again (including the field encryption key).
    restore()  rebuilds the database from that folder. A database that already holds data is left alone unless
               replacement is requested, and even then it is renamed and kept, never deleted.
"""
import hashlib
import json
import os
import re
import shutil
import subprocess
import zipfile
from datetime import datetime
from pathlib import Path

import psycopg
from django.conf import settings
from psycopg import sql

from core import db, migrator

DUMP = "database.dump"
FILES = "uploaded-files.zip"
MANIFEST = "manifest.json"
FORMAT = 1
# settings that travel with the data; passwords of the database server and signing secrets never do
CARRIED = ("ADMIN_NAME", "ADMIN_EMAIL", "SEED_DEMO", "DEMO_PASSWORD", "DEMO_LOGIN", "TIME_ZONE")


class SnapshotError(Exception):
    pass


def default_folder():
    return settings.DB_DIR / "snapshot"


def _call(connection, function, *args):
    return migrator._call(connection, function, *args)


def _server(cfg):
    return psycopg.connect(**db.connect_kwargs(cfg, dbname="postgres"), autocommit=True)


def _database(cfg, name, schema):
    return psycopg.connect(**db.connect_kwargs({**cfg, "dbname": name, "schema": schema}))


def find_tool(name, minimum_version):
    """Locates pg_dump / pg_restore, preferring the version closest to the server's."""
    folders = []
    if os.environ.get("PG_BIN", "").strip():
        folders.append(Path(os.environ["PG_BIN"].strip()))
    if os.name == "nt":
        folders += (Path(os.environ.get("ProgramFiles", r"C:\Program Files")) / "PostgreSQL").glob("*/bin")
    if shutil.which(name):
        folders.append(Path(shutil.which(name)).parent)

    found = []
    for folder in folders:
        tool = folder / (f"{name}.exe" if os.name == "nt" else name)
        if tool.is_file():
            output = subprocess.run([str(tool), "--version"], capture_output=True, text=True).stdout
            version = re.search(r"\)\s+(\d+)", output)
            if version and int(version.group(1)) >= minimum_version:
                found.append((int(version.group(1)), str(tool)))
    if not found:
        raise SnapshotError(f"{name} {minimum_version} or newer was not found. Install PostgreSQL {minimum_version} "
                            "or set PG_BIN in .env to its bin folder.")
    return min(found)[1]


def _run(tool, cfg, *arguments):
    command = [tool, f"--host={cfg['host']}", f"--port={cfg['port']}", f"--username={cfg['user']}",
               "--no-password", "--no-owner", "--no-privileges", *arguments]
    result = subprocess.run(command, env={**os.environ, "PGPASSWORD": cfg["password"]},
                            capture_output=True, text=True, errors="replace")
    if result.returncode != 0:
        raise SnapshotError(f"{Path(tool).stem} failed:\n{result.stderr.strip()[-2000:]}")


def _checksum(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


# ---------------------------------------------------------------- export
def export(folder=None):
    folder = Path(folder or default_folder())
    folder.mkdir(parents=True, exist_ok=True)
    migrator.migrate()  # the copy always matches the current SQL scripts
    cfg = db.config()
    new = {name: folder / f"{name}.new" for name in (DUMP, FILES, MANIFEST)}

    with psycopg.connect(**db.connect_kwargs(cfg)) as connection:
        # row counts and dump are taken from the same instant, even while the application is in use
        connection.isolation_level = psycopg.IsolationLevel.REPEATABLE_READ
        with connection.transaction():
            version = connection.info.server_version // 10000
            instant = _call(connection, "pg_export_snapshot")
            info = _call(connection, "fn_snapshot_info")
            _run(find_tool("pg_dump", version), cfg, "--format=custom", f"--snapshot={instant}",
                 f"--file={new[DUMP]}", f"--dbname={cfg['dbname']}")

    missing = []
    with zipfile.ZipFile(new[FILES], "w", zipfile.ZIP_DEFLATED) as archive:
        for relative in info["files"]:
            source = settings.MEDIA_ROOT / relative
            if source.is_file():
                archive.write(source, relative)
            else:
                missing.append(relative)

    carried = {key: os.environ[key] for key in CARRIED if os.environ.get(key)}
    carried["FIELD_ENCRYPTION_KEY"] = settings.FIELD_ENCRYPTION_KEY
    manifest = {
        "format": FORMAT,
        "created_at": datetime.now().astimezone().isoformat(timespec="seconds"),
        "database": cfg["dbname"],
        "schema": cfg["schema"],
        "server_version": version,
        "tables": info["tables"],
        "files": len(info["files"]) - len(missing),
        "missing_files": missing,
        "checksums": {DUMP: _checksum(new[DUMP]), FILES: _checksum(new[FILES])},
        "settings": carried,
    }
    new[MANIFEST].write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    for name, path in new.items():
        os.replace(path, folder / name)
    return manifest


# ---------------------------------------------------------------- restore
def load_manifest(folder=None):
    """The manifest of a complete, undamaged copy; None when there is no copy."""
    folder = Path(folder or default_folder())
    if not (folder / MANIFEST).is_file():
        return None
    manifest = json.loads((folder / MANIFEST).read_text(encoding="utf-8"))
    if manifest.get("format") != FORMAT:
        raise SnapshotError("The database copy was made by a different version of SocietyConnect.")
    for name, expected in manifest["checksums"].items():
        if not (folder / name).is_file() or _checksum(folder / name) != expected:
            raise SnapshotError(f"{folder / name} is missing or damaged. Copy the package again.")
    return manifest


def _exists(server, name):
    try:
        _call(server, "pg_database_size", name)
        return True
    except psycopg.errors.InvalidCatalogName:
        return False


def _has_data(cfg, name, schema):
    with _database(cfg, name, schema) as connection:
        return _call(connection, "to_regclass", f'"{schema}".users') is not None


def _rename(server, old, new):
    try:
        server.execute(sql.SQL("ALTER DATABASE {} RENAME TO {}").format(sql.Identifier(old), sql.Identifier(new)))
    except psycopg.errors.ObjectInUse as error:
        raise SnapshotError(f'Database "{old}" is in use. Close SocietyConnect and any pgAdmin query windows, '
                            "then run this again.") from error


def restore(folder=None, replace=False, confirm=None, env_file=None):
    """Returns {"status": "no-copy" | "kept" | "cancelled" | "restored", ...}."""
    folder = Path(folder or default_folder())
    manifest = load_manifest(folder)
    if manifest is None:
        return {"status": "no-copy"}
    cfg = db.config()
    name, schema = cfg["dbname"], manifest["schema"]
    stamp = datetime.now().strftime("%Y%m%d%H%M%S%f")[:17]
    backup = None

    with _server(cfg) as server:
        version = server.info.server_version // 10000
        if version < manifest["server_version"]:
            raise SnapshotError(f"The database copy needs PostgreSQL {manifest['server_version']} or newer; "
                                f"the server on port {cfg['port']} is version {version}.")
        exists = _exists(server, name)
        if exists and _has_data(cfg, name, schema):
            if not replace:
                return {"status": "kept", "database": name}
            if confirm and not confirm(name):
                return {"status": "cancelled", "database": name}

        # build beside the target and swap in only after the copy is verified
        building = f"{name[:30]}_restoring_{stamp}"
        server.execute(sql.SQL("CREATE DATABASE {} ENCODING 'UTF8' TEMPLATE template0").format(sql.Identifier(building)))
        swapped = False
        try:
            _run(find_tool("pg_restore", manifest["server_version"]), cfg, "--exit-on-error", "--single-transaction",
                 f"--dbname={building}", str(folder / DUMP))
            with _database(cfg, building, schema) as connection:
                counts = _call(connection, "fn_snapshot_info")["tables"]
            if counts != manifest["tables"]:
                differing = sorted(t for t in {*counts, *manifest["tables"]} if counts.get(t) != manifest["tables"].get(t))
                raise SnapshotError(f"The restored data does not match the copy (tables: {', '.join(differing)}).")
            if exists:
                backup = f"{name[:30]}_backup_{stamp}"
                _rename(server, name, backup)
            try:
                _rename(server, building, name)
            except BaseException:
                if backup:
                    _rename(server, backup, name)
                raise
            swapped = True
        finally:
            if not swapped:  # only ever removes the half built database created above
                server.execute(sql.SQL("DROP DATABASE IF EXISTS {} WITH (FORCE)").format(sql.Identifier(building)))

    copied = _restore_files(folder / FILES)
    _update_env(Path(env_file or settings.BASE_DIR / ".env"), manifest["settings"], schema)
    return {"status": "restored", "database": name, "backup": backup, "files": copied,
            "tables": len(manifest["tables"]), "rows": sum(manifest["tables"].values()),
            "created_at": manifest["created_at"]}


def _restore_files(archive_path):
    root = settings.MEDIA_ROOT
    copied = 0
    with zipfile.ZipFile(archive_path) as archive:
        for name in archive.namelist():
            target = (root / name).resolve()
            if not target.is_relative_to(root):
                raise SnapshotError(f"Unsafe file name in the copy: {name}")
            if not target.exists():
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(archive.read(name))
                copied += 1
    return copied


def _env_line(key, value):
    if re.search(r"[\s#'\"]", value):
        value = "'" + value.replace("\\", "\\\\").replace("'", "\\'") + "'"
    return f"{key}={value}"


def _update_env(path, values, schema):
    lines = path.read_text(encoding="utf-8-sig").splitlines() if path.is_file() else []
    for key, value in values.items():
        line = _env_line(key, value)
        positions = [i for i, existing in enumerate(lines) if existing.startswith(f"{key}=")]
        if positions:
            lines[positions[0]] = line
        else:
            lines.append(line)
    lines = [re.sub(r"(?i)(SearchPath=)[^;'\"]+", lambda m: m.group(1) + schema, line)
             if line.startswith("DB_CONNECTION=") else line for line in lines]
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
