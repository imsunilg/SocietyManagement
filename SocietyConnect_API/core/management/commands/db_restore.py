from django.core.management.base import BaseCommand

from core import snapshot


class Command(BaseCommand):
    help = "Rebuilds the database from the copy in SocietyConnect_DB/snapshot, if there is one."

    def add_arguments(self, parser):
        parser.add_argument("--replace", action="store_true",
                            help="Replace a database that already holds data. The old one is renamed and kept.")
        parser.add_argument("--yes", action="store_true", help="Do not ask for confirmation with --replace.")

    def handle(self, *args, **options):
        def confirm(name):
            self.stdout.write(f'\nDatabase "{name}" already holds data. It will be renamed (kept as a backup) '
                              "and the packaged copy takes its place.")
            try:
                return input("Type REPLACE to continue: ").strip() == "REPLACE"
            except EOFError:
                return False

        try:
            result = snapshot.restore(replace=options["replace"], confirm=None if options["yes"] else confirm)
        except snapshot.SnapshotError as error:
            self.stderr.write(str(error))
            raise SystemExit(1)

        status = result["status"]
        if status == "no-copy":
            self.stdout.write("No database copy in SocietyConnect_DB/snapshot; a new database is prepared instead.")
        elif status == "kept":
            self.stdout.write(f'Database "{result["database"]}" already holds data and was left unchanged. '
                              "(To load the packaged copy instead: setup-database.bat -ReplaceDatabase)")
        elif status == "cancelled":
            self.stdout.write("Nothing was changed.")
        else:
            self.stdout.write(f'Database "{result["database"]}" created from the copy of {result["created_at"]}: '
                              f'{result["tables"]} tables, {result["rows"]} rows verified, '
                              f'{result["files"]} uploaded file(s) added.')
            if result["backup"]:
                self.stdout.write(f'The previous database is kept as "{result["backup"]}".')
