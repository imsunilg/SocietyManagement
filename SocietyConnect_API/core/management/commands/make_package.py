from django.core.management.base import BaseCommand

from core import package, snapshot


class Command(BaseCommand):
    help = "Creates a ZIP with the project and a copy of the current database for setup on another computer."

    def handle(self, *args, **options):
        try:
            path, manifest = package.build()
        except snapshot.SnapshotError as error:
            self.stderr.write(str(error))
            raise SystemExit(1)

        self.stdout.write(f'Database "{manifest["database"]}" copied: {len(manifest["tables"])} tables, '
                          f'{sum(manifest["tables"].values())} rows, {manifest["files"]} uploaded file(s). '
                          f'Needs PostgreSQL {manifest["server_version"]} or newer.')
        if manifest["missing_files"]:
            self.stdout.write(f'Warning: {len(manifest["missing_files"])} uploaded file(s) listed in the database '
                              "were not found on disk.")
        self.stdout.write(f"\nPackage created ({path.stat().st_size / 1024 / 1024:.1f} MB):\n  {path}\n")
        self.stdout.write("Copy it to the other computer, extract it and double-click setup.bat.")
        self.stdout.write("PRIVATE: it contains your data and the key that decrypts identity numbers.")
